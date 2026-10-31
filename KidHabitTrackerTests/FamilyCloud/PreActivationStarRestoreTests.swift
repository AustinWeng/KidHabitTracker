import SwiftData
import XCTest
@testable import KidHabitTracker

/// 1.17.1：「雙向同步前的備份」一鍵還原星星（`PreActivationStarRestore`）。
///
/// 給已經在 1.17.0 啟用、星星被對齊成家庭資料舊值的家長：備份裡比現在多的星星逐位補回來（`adj:` 事件），
/// 只動星星、絕不減星；讀不到的檔案要明說，不可靜默。
@MainActor
final class PreActivationStarRestoreTests: XCTestCase {

    private let code = "RESTORE001"
    private let epoch = "EPOCH-1"
    private let member = "member-1"
    private let now = Date(timeIntervalSinceReferenceDate: 780_000_000)

    private var root: URL!
    private var outbox: StarEventOutbox!
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("PreActivationStarRestoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        outbox = StarEventOutbox(directory: root.appendingPathComponent("SyncOutbox", isDirectory: true))
        suiteName = "PreActivationStarRestoreTests-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        StarEventRecorder.shared.configure(outbox: outbox, defaults: defaults)
        StarEventRecorder.shared.deactivate(code: code)
    }

    override func tearDown() async throws {
        StarEventRecorder.shared.deactivate(code: code)
        StarEventRecorder.shared.configure(outbox: .default(), defaults: .standard)
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: outbox.directory.path)
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - plan（純函式）

    func testPositiveDifferenceIsPlanned() {
        let kid = UUID()
        let items = PreActivationStarRestore.plan(
            backup: snapshot([childSnap(kid, "小明", stars: 42, total: 60)]),
            current: [currentKid(kid, "小明", stars: 37, total: 50)])

        XCTAssertEqual(items.count, 1)
        let item = items[0]
        XCTAssertEqual(item.childId, kid)
        XCTAssertEqual(item.name, "小明")
        XCTAssertEqual(item.currentStars, 37)
        XCTAssertEqual(item.backupStars, 42)
        XCTAssertEqual(item.dCur, 5)
        XCTAssertEqual(item.currentTotal, 50)
        XCTAssertEqual(item.backupTotal, 60)
        XCTAssertEqual(item.dTot, 10)
    }

    func testZeroDifferenceIsNotPlanned() {
        let kid = UUID()
        let items = PreActivationStarRestore.plan(
            backup: snapshot([childSnap(kid, "小明", stars: 37, total: 50)]),
            current: [currentKid(kid, "小明", stars: 37, total: 50)])
        XCTAssertTrue(items.isEmpty)
    }

    /// 絕不減星：備份比現在少（之後又加了星）的小孩不列入。
    func testNegativeDifferenceIsIgnored() {
        let kid = UUID()
        let items = PreActivationStarRestore.plan(
            backup: snapshot([childSnap(kid, "小明", stars: 30, total: 40)]),
            current: [currentKid(kid, "小明", stars: 37, total: 50)])
        XCTAssertTrue(items.isEmpty)
    }

    /// 配不到的小孩（備份裡才有、現在才有、備份沒有 id）一律忽略。
    func testUnmatchedChildrenAreIgnored() {
        let onlyInBackup = UUID(), onlyNow = UUID(), matched = UUID()
        let items = PreActivationStarRestore.plan(
            backup: snapshot([childSnap(onlyInBackup, "小寶", stars: 99, total: 99),
                              childSnap(nil, "無名", stars: 99, total: 99),
                              childSnap(matched, "小明", stars: 42, total: 50)]),
            current: [currentKid(onlyNow, "沛沛", stars: 0, total: 0),
                      currentKid(matched, "小明", stars: 40, total: 50)])
        XCTAssertEqual(items.map(\.childId), [matched])
        XCTAssertEqual(items.first?.dCur, 2)
        XCTAssertEqual(items.first?.dTot, 0)
    }

    /// 只有累積星星比較多：目前星星不動（差額 0，不扣），累積補回。
    func testOnlyTotalStarsHigherRestoresTheTotalWithoutTouchingCurrent() {
        let kid = UUID()
        let items = PreActivationStarRestore.plan(
            backup: snapshot([childSnap(kid, "小明", stars: 30, total: 70)]),
            current: [currentKid(kid, "小明", stars: 37, total: 50)])
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items.first?.dCur, 0, "目前星星備份比較少：不扣")
        XCTAssertEqual(items.first?.dTot, 20)
    }

    /// UserProfile 版本只看小孩（家長也是 UserProfile）。
    func testPlanFromProfilesSkipsParents() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let family = Family(name: "測試家庭", parentPIN: "0000")
        context.insert(family)
        let kid = UserProfile(family: family, name: "小明", role: .child, avatarName: "figure.child")
        kid.currentStars = 37
        kid.totalStarsEarned = 50
        context.insert(kid)
        let parent = UserProfile(family: family, name: "媽媽", role: .parent, avatarName: "person")
        context.insert(parent)
        try context.save()

        let items = PreActivationStarRestore.plan(
            backup: snapshot([childSnap(kid.id, "小明", stars: 42, total: 60),
                              childSnap(parent.id, "媽媽", stars: 10, total: 10)]),
            children: [kid, parent])
        XCTAssertEqual(items.map(\.childId), [kid.id])
    }

    // MARK: - 讀檔

    /// 備份是 `familyExportData` 寫的（ISO8601、排序鍵）；讀回來的就是當時的星星。
    func testBackupWrittenByTheActivationFlowDecodes() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let family = Family(name: "測試家庭", parentPIN: "0000")
        context.insert(family)
        let kid = UserProfile(family: family, name: "小明", role: .child, avatarName: "figure.child")
        kid.currentStars = 42
        kid.totalStarsEarned = 60
        kid.starsUpdatedAt = now
        context.insert(kid)
        try context.save()
        let data = try XCTUnwrap(SettingsView.familyExportData(family: family, profiles: family.profiles ?? []))
        let url = try PreActivationBackup.write(data, code: code, now: now, in: root.appendingPathComponent("b"))

        let backup = try PreActivationStarRestore.loadBackup(at: url)
        let snap = try XCTUnwrap(backup.children.first { $0.id == kid.id })
        XCTAssertEqual(snap.currentStars, 42)
        XCTAssertEqual(snap.totalStarsEarned, 60)
    }

    /// 壞掉的檔案、讀不到的檔案、較新版本的檔案：都要丟錯（畫面顯示），不可靜默。
    func testUnreadableOrNewerBackupsThrow() throws {
        XCTAssertThrowsError(try PreActivationStarRestore.decodeBackup(Data("not json".utf8))) { error in
            XCTAssertEqual(error as? PreActivationStarRestore.RestoreError, .unreadable)
        }
        XCTAssertThrowsError(try PreActivationStarRestore.loadBackup(at: root.appendingPathComponent("missing.json"))) {
            XCTAssertEqual($0 as? PreActivationStarRestore.RestoreError, .unreadable)
        }
        let newer = Data("{\"version\": \(FamilySnapshotData.currentVersion + 1)}".utf8)
        XCTAssertThrowsError(try PreActivationStarRestore.decodeBackup(newer)) { error in
            XCTAssertEqual(error as? PreActivationStarRestore.RestoreError, .fromNewerApp)
        }
        for error in [PreActivationStarRestore.RestoreError.unreadable, .fromNewerApp, .saveFailed] {
            XCTAssertFalse((error.errorDescription ?? "").isEmpty)
        }
    }

    // MARK: - 套用

    /// 1.16 路線（記錄器未啟用）：直接補回、存檔，不寫任何事件。
    func testApplyRestoresStarsDirectlyWhenRecordingIsOff() throws {
        let fixture = try seed(stars: 37, total: 50)
        let items = PreActivationStarRestore.plan(
            backup: snapshot([childSnap(fixture.kid.id, "小明", stars: 42, total: 60)]),
            children: [fixture.kid])

        XCTAssertEqual(try PreActivationStarRestore.apply(items, children: [fixture.kid], context: fixture.context).count, 1)
        XCTAssertEqual(fixture.kid.currentStars, 42)
        XCTAssertEqual(fixture.kid.totalStarsEarned, 60)
        XCTAssertFalse(fixture.context.hasChanges, "已經存檔")
        XCTAssertTrue(outbox.allEvents(code: code).isEmpty)
    }

    /// 已啟用雙向同步：每位一筆 `adj:` 事件（committed，下一輪同步送出），本機同時補回。
    func testApplyRecordsOneAdjustmentPerChildWhenRecording() throws {
        StarEventRecorder.shared.activate(StarEventRecorder.Session(code: code, epoch: epoch, by: member))
        let fixture = try seed(stars: 37, total: 50)
        let items = PreActivationStarRestore.plan(
            backup: snapshot([childSnap(fixture.kid.id, "小明", stars: 42, total: 60)]),
            children: [fixture.kid])

        XCTAssertEqual(try PreActivationStarRestore.apply(items, children: [fixture.kid], context: fixture.context).count, 1)
        let events = outbox.committedEvents(code: code)
        XCTAssertEqual(events.count, 1, "存檔成功才 commit")
        XCTAssertTrue(events[0].src.hasPrefix("adj:"))
        XCTAssertEqual(events[0].child, fixture.kid.id)
        XCTAssertEqual(events[0].dCur, 5)
        XCTAssertEqual(events[0].dTot, 10)
        XCTAssertEqual(fixture.kid.currentStars, 42)
    }

    // MARK: - Codex 審查修正：差額以套用當下的星數重算

    /// 預覽 37 → 42（+5），按［還原］之前已經同步成 42：不能再補 +5 變 47——什麼都不加、不記事件。
    func testApplySkipsAChildAlreadyCaughtUpBeforeConfirming() throws {
        StarEventRecorder.shared.activate(StarEventRecorder.Session(code: code, epoch: epoch, by: member))
        let fixture = try seed(stars: 37, total: 50)
        let items = PreActivationStarRestore.plan(
            backup: snapshot([childSnap(fixture.kid.id, "小明", stars: 42, total: 60)]),
            children: [fixture.kid])
        XCTAssertEqual(items.first?.dCur, 5, "預覽當下是 +5")
        fixture.kid.currentStars = 42
        fixture.kid.totalStarsEarned = 60
        try fixture.context.save()

        let restored = try PreActivationStarRestore.apply(items, children: [fixture.kid], context: fixture.context)

        XCTAssertTrue(restored.isEmpty)
        XCTAssertEqual(fixture.kid.currentStars, 42, "不會變成 47")
        XCTAssertEqual(fixture.kid.totalStarsEarned, 60)
        XCTAssertTrue(outbox.allEvents(code: code).isEmpty, "沒有差額就不記事件")
    }

    /// 確認前已經漲到 40：只補還缺的 +2（事件與回傳的清單都是 +2）。
    func testApplyOnlyAddsWhatIsStillMissingAtApplyTime() throws {
        StarEventRecorder.shared.activate(StarEventRecorder.Session(code: code, epoch: epoch, by: member))
        let fixture = try seed(stars: 37, total: 50)
        let items = PreActivationStarRestore.plan(
            backup: snapshot([childSnap(fixture.kid.id, "小明", stars: 42, total: 60)]),
            children: [fixture.kid])
        fixture.kid.currentStars = 40
        fixture.kid.totalStarsEarned = 60
        try fixture.context.save()

        let restored = try PreActivationStarRestore.apply(items, children: [fixture.kid], context: fixture.context)

        XCTAssertEqual(restored.count, 1)
        XCTAssertEqual(restored.first?.currentStars, 40, "結果提示用套用當下的數字")
        XCTAssertEqual(restored.first?.dCur, 2)
        XCTAssertEqual(restored.first?.dTot, 0)
        XCTAssertEqual(fixture.kid.currentStars, 42)
        XCTAssertEqual(fixture.kid.totalStarsEarned, 60)
        let events = outbox.committedEvents(code: code)
        XCTAssertEqual(events.map(\.dCur), [2])
        XCTAssertEqual(events.map(\.dTot), [0])
        XCTAssertTrue(PreActivationBackupsView.restoreLines(restored).joined().contains("+2"))
    }

    /// 累積星星同理：預覽 50 → 60（+10），確認前已經是 58 → 只補 +2；已經超過備份就不補（不扣）。
    func testApplyRecomputesTheTotalAtApplyTime() throws {
        let fixture = try seed(stars: 37, total: 50)
        let items = PreActivationStarRestore.plan(
            backup: snapshot([childSnap(fixture.kid.id, "小明", stars: 42, total: 60)]),
            children: [fixture.kid])
        fixture.kid.currentStars = 42
        fixture.kid.totalStarsEarned = 58
        try fixture.context.save()

        let restored = try PreActivationStarRestore.apply(items, children: [fixture.kid], context: fixture.context)
        XCTAssertEqual(restored.first?.dCur, 0)
        XCTAssertEqual(restored.first?.dTot, 2)
        XCTAssertEqual(fixture.kid.currentStars, 42)
        XCTAssertEqual(fixture.kid.totalStarsEarned, 60)

        fixture.kid.totalStarsEarned = 70
        try fixture.context.save()
        XCTAssertTrue(try PreActivationStarRestore.apply(items, children: [fixture.kid], context: fixture.context).isEmpty)
        XCTAssertEqual(fixture.kid.totalStarsEarned, 70, "比備份多就不動")
    }

    /// 記錄寫入失敗：整批回捲、一顆星都不改，丟 `.saveFailed`。
    func testApplyFailureLeavesStarsUntouched() throws {
        StarEventRecorder.shared.activate(StarEventRecorder.Session(code: code, epoch: epoch, by: member))
        try FileManager.default.createDirectory(at: outbox.directory, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: outbox.directory.path)
        let fixture = try seed(stars: 37, total: 50)
        let items = PreActivationStarRestore.plan(
            backup: snapshot([childSnap(fixture.kid.id, "小明", stars: 42, total: 60)]),
            children: [fixture.kid])

        XCTAssertThrowsError(try PreActivationStarRestore.apply(items, children: [fixture.kid],
                                                                context: fixture.context)) { error in
            XCTAssertEqual(error as? PreActivationStarRestore.RestoreError, .saveFailed)
        }
        XCTAssertEqual(fixture.kid.currentStars, 37)
        XCTAssertEqual(fixture.kid.totalStarsEarned, 50)
        XCTAssertFalse(StarEventRecorder.shared.transactionFailed, "失敗的交易已經丟掉")
    }

    // MARK: - 接線

    func testBackupScreenOffersTheGatedRestore() throws {
        let page = try source("KidHabitTracker/Views/Parent/TwoWaySyncSettingsViews.swift")
        XCTAssertTrue(page.contains("Label(\"還原這份備份的星星\", systemImage: \"star.circle\")"))
        XCTAssertTrue(page.contains("ParentPINGateSheet("), "還原前先過家長 PIN")
        XCTAssertTrue(page.contains("PreActivationStarRestore.loadBackup(at: url)"))
        // 1.17.1 第二輪（F6）：事件 id 由（備份檔名、小孩）推導，所以呼叫端要帶檔名。
        XCTAssertTrue(page.contains("PreActivationStarRestore.apply(plan.items, backupName: plan.backupName,"))
        XCTAssertTrue(page.contains("PreActivationStarRestore.alreadyRestored("), "已還原過的小孩不再列")
        XCTAssertTrue(page.contains("CloudKitSyncService.shared.canonicalCurrentStars(code: code)"),
                      "確認視窗的「家庭資料目前 N 顆」讀 canonical")
        XCTAssertTrue(page.contains("if restored.isEmpty {"), "套用當下已經沒有差額：照實說、不同步")
        XCTAssertTrue(page.contains("CloudKitSyncService.shared.sync("), "還原後立即同步")
        XCTAssertTrue(page.contains("這份備份的星星沒有比現在多"), "沒有正差額要明說、不動資料")
        XCTAssertTrue(page.contains("ShareLink(item: entry.url)"), "原本的分享還在")
    }

    func testRestoreSummaryListsEachChange() {
        let item = PreActivationStarRestore.Item(childId: UUID(), name: "小明", currentStars: 37, backupStars: 42,
                                                 currentTotal: 50, backupTotal: 60, dCur: 5, dTot: 10)
        let summary = PreActivationBackupsView.restoreSummary([item])
        XCTAssertTrue(summary.contains("37"), summary)
        XCTAssertTrue(summary.contains("42"), summary)
        XCTAssertTrue(summary.contains("+5"), summary)
        XCTAssertTrue(summary.contains("+10"), summary)
        XCTAssertTrue(summary.contains("小明"), summary)
    }

    // MARK: - 1.17.1 第二輪（F6）：同一份備份對同一個小孩只補一次

    /// 事件 id 由（備份檔名、小孩）推導：同一組永遠同一個 id，換檔名或換小孩就不同；src 是 `adj:`（雜湊後看不到代碼）。
    func testRestoreEventIdIsReproducibleFromBackupNameAndChild() {
        let kid = UUID(), other = UUID()
        let name = "\(code)-20261030-101500.json"
        let first = PreActivationStarRestore.restoreSource(backupName: name, childId: kid)
        XCTAssertEqual(first, PreActivationStarRestore.restoreSource(backupName: name, childId: kid))
        XCTAssertTrue(first.hasPrefix("adj:"), first)
        XCTAssertFalse(first.contains(code), "記錄上不出現家庭代碼")
        XCTAssertNotEqual(first, PreActivationStarRestore.restoreSource(backupName: "\(code)-20261031-090000.json",
                                                                       childId: kid))
        XCTAssertNotEqual(first, PreActivationStarRestore.restoreSource(backupName: name, childId: other))
        XCTAssertEqual(PreActivationStarRestore.restoreEventId(backupName: name, childId: kid),
                       StarEventLedger.eventId(src: first))
    }

    /// 同一份備份按兩次：第一次 37 → 42 記一筆；小孩接著花掉 10 顆（32），備份看起來又「多 10」——
    /// 第二次**跳過**、不記第二筆、不改星星（以前每次一個新 `adj:`，建立者會套用兩次）。
    func testSameBackupAppliedTwiceRecordsOnlyOneEvent() throws {
        StarEventRecorder.shared.activate(StarEventRecorder.Session(code: code, epoch: epoch, by: member))
        let fixture = try seed(stars: 37, total: 50)
        let backup = snapshot([childSnap(fixture.kid.id, "小明", stars: 42, total: 60)])
        let name = "\(code)-20261030-101500.json"

        let first = try PreActivationStarRestore.apply(
            PreActivationStarRestore.plan(backup: backup, children: [fixture.kid]),
            backupName: name, children: [fixture.kid], context: fixture.context, defaults: defaults)
        XCTAssertEqual(first.count, 1)
        XCTAssertEqual(fixture.kid.currentStars, 42)
        let id = PreActivationStarRestore.restoreEventId(backupName: name, childId: fixture.kid.id)
        XCTAssertEqual(outbox.committedEvents(code: code).map(\.id), [id])
        XCTAssertTrue(PreActivationStarRestore.restoredEventIds(in: defaults).contains(id), "成功才記下")

        fixture.kid.currentStars = 32   // 小孩花掉 10 顆
        try fixture.context.save()
        let again = PreActivationStarRestore.plan(backup: backup, children: [fixture.kid])
        XCTAssertEqual(again.first?.dCur, 10, "備份看起來又多 10")
        XCTAssertEqual(PreActivationStarRestore.alreadyRestored(again, backupName: name,
                                                                recorded: PreActivationStarRestore.knownRestoreIds(defaults: defaults)),
                       [fixture.kid.id], "畫面在清單就先拿掉")
        let second = try PreActivationStarRestore.apply(again, backupName: name, children: [fixture.kid],
                                                        context: fixture.context, defaults: defaults)
        XCTAssertTrue(second.isEmpty, "同一份備份對同一個小孩只補一次")
        XCTAssertEqual(fixture.kid.currentStars, 32)
        XCTAssertEqual(outbox.allEvents(code: code).count, 1, "只有一筆事件")

        // outbox 已經被建立者套用清掉之後（只剩本機記錄），一樣擋得住。
        try outbox.remove(ids: [id], code: code)
        XCTAssertTrue(try PreActivationStarRestore.apply(again, backupName: name, children: [fixture.kid],
                                                         context: fixture.context, defaults: defaults).isEmpty)
        XCTAssertTrue(outbox.allEvents(code: code).isEmpty)
    }

    /// 兩份不同的備份：各自一筆（id 不同），第二份只補它比現在多的部分。
    func testTwoDifferentBackupsEachRecordOneEvent() throws {
        StarEventRecorder.shared.activate(StarEventRecorder.Session(code: code, epoch: epoch, by: member))
        let fixture = try seed(stars: 37, total: 50)
        let older = "\(code)-20261029-080000.json", newer = "\(code)-20261030-101500.json"

        _ = try PreActivationStarRestore.apply(
            PreActivationStarRestore.plan(backup: snapshot([childSnap(fixture.kid.id, "小明", stars: 40, total: 53)]),
                                          children: [fixture.kid]),
            backupName: older, children: [fixture.kid], context: fixture.context, defaults: defaults)
        _ = try PreActivationStarRestore.apply(
            PreActivationStarRestore.plan(backup: snapshot([childSnap(fixture.kid.id, "小明", stars: 42, total: 60)]),
                                          children: [fixture.kid]),
            backupName: newer, children: [fixture.kid], context: fixture.context, defaults: defaults)

        let events = outbox.committedEvents(code: code)
        XCTAssertEqual(Set(events.map(\.id)),
                       [PreActivationStarRestore.restoreEventId(backupName: older, childId: fixture.kid.id),
                        PreActivationStarRestore.restoreEventId(backupName: newer, childId: fixture.kid.id)])
        XCTAssertEqual(events.map(\.dCur).reduce(0, +), 5, "37 → 40（+3）→ 42（+2），不重複加")
        XCTAssertEqual(fixture.kid.currentStars, 42)
    }

    /// 確認視窗：每位小孩多一行「家庭資料目前 N 顆」（canonical）；讀不到 canonical 時不寫那一行。
    func testRestoreSummaryShowsTheFamilyDataStars() {
        let kid = UUID()
        let item = PreActivationStarRestore.Item(childId: kid, name: "小明", currentStars: 37, backupStars: 42,
                                                 currentTotal: 50, backupTotal: 60, dCur: 5, dTot: 10)
        let withFamily = PreActivationBackupsView.restoreSummary([item], familyStars: [kid: 40])
        let familyLine = String(localized: "\(item.name)：家庭資料目前 \(40) 顆")
        XCTAssertTrue(withFamily.contains(familyLine), withFamily)
        XCTAssertTrue(withFamily.contains("40"), withFamily)
        let offline = PreActivationBackupsView.restoreSummary([item])
        XCTAssertFalse(offline.contains("40"), offline)
    }

    // MARK: - 1.17.1 第二輪（S2：F5／F6／M12／M13／H3／M1）新字串三語

    /// 第二輪 S2 新增的字串，編進 App bundle 的 en／ja 表都查得到（不是退回中文 key）。
    func testRound2S2StringsAreLocalizedInEnglishAndJapanese() throws {
        let keys = [
            // F5 校正星星
            "差額會記成一筆星星調整，同步給全家。累積星星（決定等級）會跟著同樣增減。",
            "累積星星會變成 %lld（等級：%@）",
            "往下校正時累積星星也會一起減少，等級可能下降。",
            // F6 還原星星
            "%@：家庭資料目前 %lld 顆",
            "這份備份的星星已經還原過了，同一份備份不會再補一次。",
            // M12 家庭成員頁
            "超過 60 天沒同步",
            "這台超過 60 天沒有傳回修改，之前的修改不會再合併進家庭資料（星星照常）。請在那台打開點點任務同步一次。",
            // M13 清除確認頁
            "「雙向同步前的備份」也會一起刪除。需要的話，請先到「設定 → 資料管理 → 雙向同步前的備份」分享保存。",
            // H3 建立者只清除這台
            "還有變動沒有發布給家庭",
            "這台還有 %lld 筆星星變動、%lld 筆刪除紀錄還沒發布給家庭，清除之後就送不出去了。要先連上網路再試一次嗎？",
            // M1 小孩端入口
            "需要家長在這台完成一次設定",
            "請家長點這裡、輸入家長 PIN。完成之前，這台的任務和星星不會傳給全家。",
            "這台要由家長完成一次設定，請輸入家長 PIN。",
        ]
        for lproj in ["en", "ja"] {
            let path = try XCTUnwrap(Bundle.main.path(forResource: lproj, ofType: "lproj"), lproj)
            let bundle = try XCTUnwrap(Bundle(path: path))
            for key in keys {
                let value = bundle.localizedString(forKey: key, value: "MISSING", table: nil)
                XCTAssertNotEqual(value, "MISSING", "\(lproj) 缺：\(key)")
                XCTAssertNotEqual(value, key, "\(lproj) 還是中文原文：\(key)")
            }
            XCTAssertEqual(bundle.localizedString(
                forKey: "差額會記成一筆星星調整，同步給全家。往下校正時累積星星不會減少（等級不倒退）。",
                value: "MISSING", table: nil), "MISSING", "\(lproj)：F5 改了規則，舊文案已沒有呼叫點，catalog 也拿掉")
        }
    }

    // MARK: - 1.17.1 新字串三語

    /// 1.17.1 三項修正新增的字串，編進 App bundle 的 en／ja 表都查得到（不是退回中文 key）。
    /// 「%lld 顆」的英文是複數變化（stringsdict），不在這張表裡比對。
    func testHotfix1171StringsAreLocalizedInEnglishAndJapanese() throws {
        let keys = [
            // 修復 3：校正星星
            "星星校正",
            "星星數不對時（例如同步之後變少了），家長可以直接改成正確的數字。差額會記成一筆調整，同步給全家。",
            "校正星星",
            "校正星星會改動小孩的星星，請輸入家長 PIN。",
            "目標星數",
            "%lld → %lld（%@）",
            "差額會記成一筆星星調整，同步給全家。累積星星（決定等級）會跟著同樣增減。",
            "星星校正沒有存成功，星星沒有變動，請再試一次。",
            "這台分辨不出這個差異來自哪裡，為了不重複加星，只能以家庭資料為準；需要的話可到「設定 → 小孩管理」點這個小孩，按「校正星星」調整。",
            // 修復 1：§6 保留這台多出的星星
            "保留這台多出的星星（建議）",
            "開著時，這台多出的星星會記成一筆調整，傳給建立家庭的裝置；關掉就以家庭資料為準。",
            "→ 開始後維持 %lld 顆，多出的 %lld 顆會傳給建立家庭的裝置",
            "→ 開始後會變成 %lld 顆",
            "→ 以家庭資料為準，%lld 顆",
            // 修復 2：備份還原星星
            "無法讀取這份備份，檔案可能已損壞。",
            "星星沒有還原成功，星星沒有變動，請再試一次。",
            "只想拿回星星的話，按「還原這份備份的星星」：備份裡比現在多的星星會補回來，不會動其他資料，也不會減少任何星星。",
            "還原這份備份的星星",
            "還原",
            "還原星星會改動小孩的星星，請輸入家長 PIN。",
            "這份備份的星星沒有比現在多，不需要還原。",
            "無法還原星星",
            "星星已經還原，會同步給全家。",
            "%@ %lld → %lld（+%lld）",
            "%@ 累積星星 %lld → %lld（+%lld）",
            "差額會記成星星調整，同步給全家；只會補星，不會減少任何星星。",
        ]
        for lproj in ["en", "ja"] {
            let path = try XCTUnwrap(Bundle.main.path(forResource: lproj, ofType: "lproj"), lproj)
            let bundle = try XCTUnwrap(Bundle(path: path))
            for key in keys {
                let value = bundle.localizedString(forKey: key, value: "MISSING", table: nil)
                XCTAssertNotEqual(value, "MISSING", "\(lproj) 缺：\(key)")
                XCTAssertNotEqual(value, key, "\(lproj) 還是中文原文：\(key)")
            }
            XCTAssertEqual(bundle.localizedString(
                forKey: "這台分辨不出這個差異來自哪裡，為了不重複加星，只能以家庭資料為準；需要的話請再手動調整星星。",
                value: "MISSING", table: nil), "MISSING", "\(lproj)：舊文案已沒有呼叫點，catalog 也拿掉")
        }
    }

    // MARK: - 測試世界

    private func makeContainer() throws -> ModelContainer {
        let schema = Schema([
            Family.self, UserProfile.self, TaskTemplate.self,
            TaskAssignment.self, TaskInstance.self, Reward.self,
            RewardRedemption.self, StreakRecord.self, Achievement.self,
            LevelDefinition.self, GrowthRecord.self, PenaltyRecord.self,
            DiaryEntry.self,
            TravelTrip.self, TravelPlace.self, TravelPhoto.self,
        ])
        return try ModelContainer(for: schema,
                                  configurations: [ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)])
    }

    private struct Fixture {
        let container: ModelContainer
        let context: ModelContext
        let kid: UserProfile
    }

    private func seed(stars: Int, total: Int) throws -> Fixture {
        let container = try makeContainer()
        let context = container.mainContext
        let family = Family(name: "測試家庭", parentPIN: "0000")
        context.insert(family)
        let kid = UserProfile(family: family, name: "小明", role: .child, avatarName: "figure.child")
        kid.currentStars = stars
        kid.totalStarsEarned = total
        context.insert(kid)
        try context.save()
        return Fixture(container: container, context: context, kid: kid)
    }

    private func currentKid(_ id: UUID, _ name: String, stars: Int, total: Int) -> PreActivationStarRestore.ChildStars {
        PreActivationStarRestore.ChildStars(id: id, name: name, currentStars: stars, totalStarsEarned: total)
    }

    private func childSnap(_ id: UUID?, _ name: String, stars: Int, total: Int) -> FamilySnapshotData.ChildSnap {
        .init(id: id, name: name, avatarName: "figure.child", currentStars: stars,
              totalStarsEarned: total, currentStreak: 0, longestStreak: 0,
              assignments: [], updatedAt: now, streakUpdatedAt: nil,
              starsUpdatedAt: now, lastCompletedDate: nil,
              lastDailyBonusDate: nil, lastDailyBonusAmount: nil, bonusHistory: nil,
              birthDate: nil, gender: nil, growthRecords: nil)
    }

    private func snapshot(_ children: [FamilySnapshotData.ChildSnap]) -> FamilySnapshotData {
        FamilySnapshotData(
            version: FamilySnapshotData.currentVersion, exportedAt: now, familyName: "測試家庭",
            levelDefinitions: [], taskTemplates: [], rewards: [],
            children: children, tombstones: nil, instances: nil,
            redemptions: nil, achievements: nil, penalties: nil,
            penaltyCapEnabled: nil, penaltyCap: nil, penaltySettingsUpdatedAt: nil,
            travelShareURL: nil, travelShareUpdatedAt: nil,
            travelShareGeneration: nil, travelOwnerRecordName: nil
        )
    }

    private func source(_ relativePath: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        guard let text = try? String(contentsOf: root.appendingPathComponent(relativePath), encoding: .utf8) else {
            throw XCTSkip("讀不到原始碼 \(relativePath)")
        }
        return text
    }
}
