import SwiftData
import XCTest
@testable import KidHabitTracker

/// 1.17.4 審查補修（`review_1.17.4_opus.md`）：A 的單元測試與原始碼掃描。情境測試在
/// `TimeTravelDuplicateReviewScenarioTests`。
@MainActor
final class DuplicateMergeReviewTests: XCTestCase {

    private var container: ModelContainer!
    private var context: ModelContext { container.mainContext }
    private let base = Date().addingTimeInterval(-86_400)

    override func setUp() async throws {
        container = try ModelContainer(
            for: Schema([Family.self, UserProfile.self, TaskTemplate.self, TaskAssignment.self, TaskInstance.self,
                         Reward.self, RewardRedemption.self, StreakRecord.self, Achievement.self,
                         LevelDefinition.self, GrowthRecord.self, PenaltyRecord.self, DiaryEntry.self]),
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)]
        )
    }

    override func tearDown() async throws { container = nil }

    private func family(_ offset: TimeInterval, pin: String = "0000") -> Family {
        let f = Family(name: "家", parentPIN: pin)
        f.createdAt = base.addingTimeInterval(offset)
        context.insert(f)
        return f
    }

    @discardableResult
    private func member(_ family: Family?, id: UUID = UUID(), role: UserRole = .child, stars: Int = 0,
                        clock: TimeInterval = 0, created: TimeInterval = 0) -> UserProfile {
        let p = UserProfile(family: family ?? self.family(-99_999), name: "哥哥", role: role, avatarName: "figure.child")
        if family == nil { p.family = nil }
        p.id = id
        p.currentStars = stars
        p.totalStarsEarned = stars
        p.starsUpdatedAt = base.addingTimeInterval(clock)
        p.createdAt = base.addingTimeInterval(created)
        context.insert(p)
        return p
    }

    private func source(_ relative: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        guard let text = try? String(contentsOf: root.appendingPathComponent(relative), encoding: .utf8) else {
            throw XCTSkip("讀不到原始碼 \(relative)")
        }
        return text
    }

    // MARK: - P1-1／P2-2：目前的那一列、清單

    func testLiveRowSkipsOrphanAndPicksPreferred() throws {
        let f = family(0)
        let k = UUID()
        let orphan = member(nil, id: k, stars: 7, clock: 500)     // 合併後等刪的孤兒列（family nil），排在前面
        let keeper = member(f, id: k, stars: 10, clock: 100)
        try context.save()
        XCTAssertTrue([orphan, keeper].liveRow(id: k) === keeper, "孤兒列不算，就算它排在前面、時鐘較新")
        let stale = member(f, id: k, stars: 3, clock: 50, created: 60)
        try context.save()
        XCTAssertTrue([stale, orphan, keeper].liveRow(id: k) === keeper, "同 id 多列取 ChildSnapCollapse 那一列")
        let ids = [orphan, stale, keeper, member(f, role: .parent)].liveChildren.map(\.id)
        XCTAssertEqual(ids, [k], "清單：只有小孩、不含孤兒列、同 id 一列")
    }

    /// 小孩模式四個畫面與家長端六處清單都改用共用 helper（原始碼掃描釘住接線）。
    func testScreensUseLiveHelpers() throws {
        let childScreens = ["KidHabitTracker/Views/Child/TodayView.swift", "KidHabitTracker/Views/Child/DiaryListView.swift",
                            "KidHabitTracker/Views/Child/MyProfileView.swift", "KidHabitTracker/Views/Child/RewardShopView.swift"]
        for path in childScreens {
            let text = try source(path)
            XCTAssertTrue(text.contains("allProfiles.liveRow(id: id)"), "\(path) 用 liveRow 解析目前的小孩")
            XCTAssertFalse(text.contains("allProfiles.first { $0.id == id }"), "\(path) 不再用 .first 找目前的小孩")
        }
        let lists: [(String, Int)] = [("KidHabitTracker/Views/Parent/TaskManagementView.swift", 2),
                                      ("KidHabitTracker/Views/Parent/GrowthTrackingView.swift", 1),
                                      ("KidHabitTracker/Views/Parent/ApprovalQueueView.swift", 1),
                                      ("KidHabitTracker/Views/Parent/DiaryExportView.swift", 1),
                                      ("KidHabitTracker/Views/Parent/TwoWaySyncSettingsViews.swift", 1)]
        for (path, count) in lists {
            let text = try source(path)
            XCTAssertGreaterThanOrEqual(text.components(separatedBy: "allProfiles.liveChildren").count - 1, count,
                                        "\(path) 的小孩清單用 liveChildren")
        }
        // 1.17.6 C-P1-2：同步確認卡（卡上名字）與它呼叫的兩個 service 動作也用 liveRow。
        let cards = try source("KidHabitTracker/Views/Parent/SyncConfirmationCardsView.swift")
        XCTAssertFalse(cards.contains("allProfiles.first {"), "SyncConfirmationCardsView 不再用 .first 找小孩列")
        XCTAssertTrue(cards.contains(".liveRow(id: id)"), "SyncConfirmationCardsView 用 liveRow 解析小孩列")
        let sync = try source("KidHabitTracker/Services/CloudKitSyncService.swift")
        XCTAssertFalse(sync.contains("profiles.first(where: { $0.id == childId && $0.role == .child })"),
                       "addUnexplainedDiffToFamily／adoptCanonicalStars 不再用 .first 找小孩列")
        XCTAssertGreaterThanOrEqual(sync.components(separatedBy: ".liveRow(id: childId)").count - 1, 2,
                                    "addUnexplainedDiffToFamily／adoptCanonicalStars 用 liveRow")
    }

    // MARK: - P2-3：主家庭「有小孩的優先」

    func testPrimaryPrefersFamilyWithChildrenOverParentOnly() throws {
        let parentOnly = family(0)          // 鏡射來的 F_m：家長列先接上、小孩還沒到
        member(parentOnly, role: .parent)
        let joined = family(600)            // 加入時建的 F_j：有小孩
        member(joined)
        try context.save()
        XCTAssertTrue([parentOnly, joined].primary === joined, "只有家長的 Family 排在有小孩的後面")
        let shell = family(-600)
        try context.save()
        XCTAssertTrue([shell, parentOnly].primary === parentOnly, "沒有小孩時：有成員的勝過空殼")
    }

    // MARK: - P2-4／P3-10：家長入口的 PIN

    func testPINCandidatesIncludeGroupExceptDefaultPIN() throws {
        let k = UUID()
        let primary = family(0, pin: "1111")
        let joinedCustom = family(600, pin: "2222")
        let joinedDefault = family(900, pin: "0000")
        let unrelated = family(1_200, pin: "3333")
        member(primary, id: k)
        member(joinedCustom, id: k, created: 600)
        member(joinedDefault, id: k, created: 900)
        member(unrelated)
        try context.save()
        let all = [primary, joinedCustom, joinedDefault, unrelated]
        let accepted = ParentPINCandidates.families(for: primary, among: all)
        XCTAssertTrue(accepted.first === primary)
        XCTAssertTrue(accepted.contains { $0 === joinedCustom }, "同一個家庭的另一份（自己設過 PIN）也接受")
        XCTAssertFalse(accepted.contains { $0 === joinedDefault }, "還是預設 PIN 的那一份不接受")
        XCTAssertFalse(accepted.contains { $0 === unrelated }, "不相干的家庭不接受")
        let viaAlso = ParentPINCandidates.families(for: primary, among: [primary], alsoAccept: [joinedDefault, joinedCustom])
        XCTAssertFalse(viaAlso.contains { $0 === joinedDefault }, "alsoAccept 也排除預設 PIN")
    }

    func testFailureCountsEveryComparedPIN() {
        let start = PINLockoutPolicy.State()
        let now = Date()
        XCTAssertEqual(ParentPINCandidates.registerFailure(start, compared: 3, now: now).attempts, 3,
                       "一次錯誤比對了 3 組 PIN，算 3 次失敗")
        XCTAssertEqual(ParentPINCandidates.registerFailure(start, compared: 1, now: now).attempts, 1)
    }

    func testEntryPointsUseCandidates() throws {
        let gate = try source("KidHabitTracker/Views/Shared/ParentPINGateSheet.swift")
        XCTAssertTrue(gate.contains("ParentPINCandidates.families(for: family, among: allFamilies, alsoAccept: alsoAccept)"))
        XCTAssertTrue(gate.contains("ParentPINCandidates.registerFailure(lockoutState, compared:"))
        let entry = try source("KidHabitTracker/Views/Launch/PINEntryView.swift")
        XCTAssertTrue(entry.contains("ParentPINCandidates.families(for: family, among: allFamilies)"),
                      "選人頁進家長模式也接受同一個家庭的另一份 PIN")
        XCTAssertTrue(entry.contains("ParentPINCandidates.registerFailure(lockoutState, compared:"))
    }

    // MARK: - P2-5：星星校正一律對主家庭

    func testStarCorrectionUsesPrimary() throws {
        let views = try source("KidHabitTracker/Views/Parent/StarCorrectionViews.swift")
        XCTAssertFalse(views.contains("child.family {"), "同步不再用 child.family")
        XCTAssertTrue(views.contains("families.primary"))
        let settings = try source("KidHabitTracker/Views/Parent/SettingsView.swift")
        XCTAssertFalse(settings.contains("family: child.family ?? families.primary"))
    }

    // MARK: - P2-6：目前身分那一列不見了就登出

    func testCurrentProfileGuard() throws {
        let f = family(0)
        let kid = member(f)
        let other = member(f)
        try context.save()
        XCTAssertFalse(CurrentProfileGuard.isStale(kid, in: [kid, other]))
        XCTAssertFalse(CurrentProfileGuard.isStale(nil, in: [kid]))
        XCTAssertTrue(CurrentProfileGuard.isStale(kid, in: [other]), "不在 allProfiles 就登出")
        context.delete(kid)
        XCTAssertTrue(CurrentProfileGuard.isStale(kid, in: [kid, other]), "已刪除就登出")
        let app = try source("KidHabitTracker/App/KidHabitTrackerApp.swift")
        XCTAssertTrue(app.contains(".modifier(CurrentProfileDeletionGuard("), "ContentView 掛上守門（包成 ViewModifier）")
    }

    // MARK: - 指揮官決定 1：第二階段預設關閉

    func testPhaseTwoIsOffByDefault() throws {
        let suite = "DuplicateMergeReviewTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertFalse(DuplicateMergePhaseTwo.isEnabled(defaults: defaults), "沒設過＝關閉（實機驗證後再開）")
        defaults.set(true, forKey: DuplicateMergePhaseTwo.enabledKey)
        XCTAssertTrue(DuplicateMergePhaseTwo.isEnabled(defaults: defaults))
        let lab = try source("KidHabitTracker/Views/Parent/SyncLabView.swift")
        XCTAssertTrue(lab.contains("DuplicateMergePhaseTwo.enabledKey"), "同步實驗室有開關")
        XCTAssertFalse(DuplicateMergeCopy.text(DuplicateMergeCopy.doneMessageKey).contains("自動移除"),
                       "完成訊息不承諾自動移除")
    }

    // MARK: - P3-1：日誌寫入失敗要留診斷

    func testJournalWriteFailureIsRecorded() throws {
        let blocker = FileManager.default.temporaryDirectory.appendingPathComponent("dup-journal-\(UUID().uuidString)")
        try Data("x".utf8).write(to: blocker)       // 目錄的位置是一個檔案 → 寫不進去
        defer { try? FileManager.default.removeItem(at: blocker) }
        UserDefaults.standard.removeObject(forKey: DuplicateMergeJournal.lastWriteErrorKey)
        defer { UserDefaults.standard.removeObject(forKey: DuplicateMergeJournal.lastWriteErrorKey) }
        let journal = DuplicateMergeJournal(phaseOneAt: Date(), exportSeenAt: nil, entries: [])
        XCTAssertThrowsError(try journal.write(directory: blocker))
        XCTAssertNotNil(DuplicateMergeJournal.lastWriteError(), "寫入失敗記進診斷")
        let lab = try source("KidHabitTracker/Views/Parent/SyncLabView.swift")
        XCTAssertTrue(lab.contains("DuplicateMergeJournal.lastWriteError()"), "同步實驗室看得到")
    }

    // MARK: - P3-3：合併備份的檔名、清單、清除

    func testMergeBackupNamingListingAndClearing() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dup-backup-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let f = family(0)
        let k = UUID()
        member(f, id: k)
        member(f, id: k, created: 60)
        try context.save()
        let plan = try XCTUnwrap(DuplicateMergePlan.make(scan: DuplicateFamilyDetector.scan(families: [f])))
        let urlNoCode = try DuplicateMergeBackup.write(plan: plan, code: "", now: Date(), directory: dir)
        let urlCode = try DuplicateMergeBackup.write(plan: plan, code: "ABC", now: Date().addingTimeInterval(1), directory: dir)
        XCTAssertTrue(urlNoCode.lastPathComponent.hasPrefix("merge-"), "代碼為空也是固定前綴")
        XCTAssertTrue(urlCode.lastPathComponent.hasPrefix("merge-"))
        try PreActivationBackup.write(Data("{}".utf8), code: "ABC", in: dir)
        XCTAssertTrue(PreActivationBackup.files(in: dir).allSatisfy { !$0.lastPathComponent.hasPrefix("merge-") },
                      "「雙向同步前的備份」清單不列合併備份")
        PreActivationBackup.clear(code: "", in: dir)
        let left = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        XCTAssertFalse(left.contains { $0.hasPrefix("merge-") }, "清除這台時合併備份一起刪（代碼為空也一樣）")
    }

    // MARK: - P3-4：其他三處用同一條 collapse 規則

    func testLocalStarsAndRestorePlanUseCollapseRule() throws {
        let f = family(0)
        let k = UUID()
        let fresh = member(f, id: k, stars: 10, clock: 100)
        let stale = member(f, id: k, stars: 7, clock: 50, created: 60)
        try context.save()
        XCTAssertEqual(CloudKitSyncService.localStars(of: [fresh, stale])[k]?.currentStars, 10)
        XCTAssertEqual(CloudKitSyncService.localStars(of: [stale, fresh])[k]?.currentStars, 10, "不看列順序")

        func child(_ stars: Int, clock: TimeInterval) -> FamilySnapshotData.ChildSnap {
            .init(id: k, name: "哥哥", avatarName: "figure.child", currentStars: stars, totalStarsEarned: stars,
                  currentStreak: 0, longestStreak: 0, assignments: [], updatedAt: nil, streakUpdatedAt: nil,
                  starsUpdatedAt: base.addingTimeInterval(clock), lastCompletedDate: nil, lastDailyBonusDate: nil,
                  lastDailyBonusAmount: nil, bonusHistory: nil, birthDate: nil, gender: nil, growthRecords: nil)
        }
        let backup = FamilySnapshotData(
            version: 4, exportedAt: Date(), familyName: "家", levelDefinitions: [], taskTemplates: [], rewards: [],
            children: [child(3, clock: 10), child(20, clock: 200)], tombstones: nil, instances: nil, redemptions: nil,
            achievements: nil, penalties: nil, penaltyCapEnabled: nil, penaltyCap: nil, penaltySettingsUpdatedAt: nil,
            travelShareURL: nil, travelShareUpdatedAt: nil, travelShareGeneration: nil, travelOwnerRecordName: nil)
        let items = PreActivationStarRestore.plan(
            backup: backup, current: [.init(id: k, name: "哥哥", currentStars: 5, totalStarsEarned: 5)])
        XCTAssertEqual(items.first?.backupStars, 20, "備份同 id 兩筆時取星星時鐘新的那一筆（不是先出現的）")
        let flow = try source("KidHabitTracker/Services/FamilyCloud/MemberActivationFlow.swift")
        XCTAssertTrue(flow.contains("canonical = decoded.collapsingDuplicateChildren()"), "§6 掃描也收成一筆")
    }

    // MARK: - P3-8：只在剛觀察到匯出時排延遲任務

    func testNoteMirrorExportReportsOnlyTheFirstQualifyingExport() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dup-journal-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        XCTAssertFalse(DuplicateMergePhaseTwo.noteMirrorExport(startedAt: Date(), endedAt: Date(), succeeded: true,
                                                               directory: dir), "沒有日誌不排")
        let phaseOne = Date().addingTimeInterval(-60)
        try DuplicateMergeJournal(phaseOneAt: phaseOne, exportSeenAt: nil, entries: []).write(directory: dir)
        XCTAssertFalse(DuplicateMergePhaseTwo.noteMirrorExport(startedAt: phaseOne.addingTimeInterval(-1), endedAt: Date(),
                                                               succeeded: true, directory: dir), "早於第一階段的不算")
        XCTAssertTrue(DuplicateMergePhaseTwo.noteMirrorExport(startedAt: phaseOne.addingTimeInterval(1), endedAt: Date(),
                                                              succeeded: true, directory: dir), "第一次符合的匯出")
        XCTAssertFalse(DuplicateMergePhaseTwo.noteMirrorExport(startedAt: phaseOne.addingTimeInterval(2), endedAt: Date(),
                                                               succeeded: true, directory: dir), "之後的不再排")
        let app = try source("KidHabitTracker/App/KidHabitTrackerApp.swift")
        XCTAssertTrue(app.contains("if DuplicateMergePhaseTwo.noteMirrorExport("), "App 只在回 true 時排延遲任務")
    }

    // MARK: - P3-10：文案

    func testMergeCardCopyFixes() throws {
        func table(_ lang: String) throws -> [String: String] {
            let path = try XCTUnwrap(Bundle.main.path(forResource: lang, ofType: "lproj"))
            let url = try XCTUnwrap(Bundle(path: path)?.url(forResource: "Localizable", withExtension: "strings"))
            return try XCTUnwrap(NSDictionary(contentsOf: url) as? [String: String])
        }
        let ja = try table("ja"), en = try table("en")
        let notAdjusted = DuplicateMergeCopy.starsNotAdjustedKey
        XCTAssertTrue(ja[notAdjusted]?.contains("ほしを調整") ?? false, "ja 按鈕名＝實際字串")
        XCTAssertTrue(en[notAdjusted]?.contains("Correct Stars") ?? false, "en 按鈕名＝實際字串")
        XCTAssertTrue(en[notAdjusted]?.contains("Children") ?? false, "en 區段名＝實際字串")
        for key in DuplicateMergeCopy.allKeys {
            XCTAssertFalse(ja[key]?.contains("星") ?? false, "ja 全卡用「ほし」：\(key)")
        }
        XCTAssertEqual(en[DuplicateMergeCopy.keeperBadgeKey], "Will be kept")
        // 各小孩份數逐位列出
        let k1 = UUID(), k2 = UUID()
        let a = family(0), b = family(600), c = family(900)
        let e1 = member(a, id: k1); e1.name = "哥哥"
        let e2 = member(b, id: k1, created: 600); e2.name = "哥哥"
        let y1 = member(a, id: k2); y1.name = "弟弟"
        let y2 = member(b, id: k2, created: 600); y2.name = "弟弟"
        let y3 = member(c, id: k2, created: 900); y3.name = "弟弟"
        try context.save()
        let text = try XCTUnwrap(DuplicateMergeCopy.bannerText(for: DuplicateFamilyDetector.scan(families: [a, b, c])))
        XCTAssertTrue(text.contains("哥哥 2 份") && text.contains("弟弟 3 份"), "份數逐位列出：\(text)")
        let card = try source("KidHabitTracker/Views/Parent/DuplicateMergeCard.swift")
        XCTAssertTrue(card.contains("row.createdAt.formatted("), "卡上顯示那一列的建立時間")
        XCTAssertTrue(card.contains("DuplicateMergeCopy.undecidedChildKey"), "判斷不出保留列的小孩有提示")
        let migration = try source("KidHabitTracker/Services/LegacyTravelMigration.swift")
        XCTAssertTrue(migration.contains(".primary?.id"), "舊旅行搬遷挑家庭也用 primary")
    }

    // MARK: - 鑄造憑證（全量發現）：合併引擎不自己驗 PIN

    func testMergeEngineDoesNotMintProof() throws {
        let engine = try source("KidHabitTracker/Services/DuplicateFamilyMerge.swift")
        XCTAssertFalse(engine.contains("ParentPINProof.verify("), "憑證只在 PIN 閘門鑄造")
    }
}
