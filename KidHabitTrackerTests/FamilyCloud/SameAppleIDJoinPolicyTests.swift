import CloudKit
import SwiftData
import XCTest
@testable import KidHabitTracker

/// 1.17.4 第 2 項的單元測試：決策表、查詢時的 Apple ID 關係、等待的接上規則、文案三語。
/// 情境（兩台、鏡射、下一輪走建立者路線）在 `SameAppleIDJoinScenarioTests`。
@MainActor
final class SameAppleIDJoinPolicyTests: XCTestCase {

    private var suiteName = ""
    private var defaults: UserDefaults!
    private let code = "SAMEAPPLE1"
    private var savedPin: Any?

    override func setUp() async throws {
        suiteName = "SameAppleIDJoinPolicyTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        savedPin = UserDefaults.standard.object(forKey: FamilyCreatorPin.key(for: code))
        UserDefaults.standard.removeObject(forKey: FamilyCreatorPin.key(for: code))
        ICloudSignInTestOverride.forced = true
    }

    override func tearDown() async throws {
        ICloudSignInTestOverride.forced = nil
        if let savedPin {
            UserDefaults.standard.set(savedPin, forKey: FamilyCreatorPin.key(for: code))
        } else {
            UserDefaults.standard.removeObject(forKey: FamilyCreatorPin.key(for: code))
        }
        defaults.removePersistentDomain(forName: suiteName)
    }

    // MARK: - 決策表（四列，建立者兩種寫法）

    func testDecisionTable() {
        let same = [AppleIDRelation.classify(recordCreatorName: CKCurrentUserDefaultName, currentUserName: nil),
                    AppleIDRelation.classify(recordCreatorName: "_x", currentUserName: "_x")]
        for relation in same {
            XCTAssertEqual(relation, .sameAsCreator)
            XCTAssertEqual(SameAppleIDJoinPolicy.decide(relation: relation, iCloudSyncEnabled: true, mirroringActive: true),
                           .waitForMirror, "同 Apple ID＋鏡射中 → 等")
            XCTAssertEqual(SameAppleIDJoinPolicy.decide(relation: relation, iCloudSyncEnabled: false, mirroringActive: true),
                           .joinWithWarning, "同 Apple ID＋同步關 → 照舊加入＋警告")
            XCTAssertEqual(SameAppleIDJoinPolicy.decide(relation: relation, iCloudSyncEnabled: true, mirroringActive: false),
                           .joinWithWarning, "開關開但主 store 沒有鏡射（容器退回本機）＝沒有鏡射")
        }
        let different = AppleIDRelation.classify(recordCreatorName: "_x", currentUserName: "_y")
        XCTAssertEqual(different, .differentFromCreator)
        XCTAssertEqual(SameAppleIDJoinPolicy.decide(relation: different, iCloudSyncEnabled: true, mirroringActive: true), .join)
        for unknown in [AppleIDRelation.classify(recordCreatorName: "_x", currentUserName: nil),
                        AppleIDRelation.classify(recordCreatorName: nil, currentUserName: "_y"),
                        AppleIDRelation.classify(recordCreatorName: "", currentUserName: "_y")] {
            XCTAssertEqual(unknown, .unknown)
            XCTAssertEqual(SameAppleIDJoinPolicy.decide(relation: unknown, iCloudSyncEnabled: true, mirroringActive: true),
                           .join, "拿不到 → fail-open 照舊加入")
        }
    }

    func testDecisionReadsThisDevicesSwitchAndMirroring() {
        XCTAssertEqual(SameAppleIDJoinPolicy.decide(relation: .sameAsCreator, defaults: defaults), .joinWithWarning,
                       "沒存過鏡射旗標＝沒有鏡射")
        defaults.set(true, forKey: ICloudImportGate.mirroringActiveKey)
        XCTAssertEqual(SameAppleIDJoinPolicy.decide(relation: .sameAsCreator, defaults: defaults), .waitForMirror,
                       "同步開關沒存過＝預設開")
        defaults.set(false, forKey: TravelShareSettings.iCloudSyncKey)
        XCTAssertEqual(SameAppleIDJoinPolicy.decide(relation: .sameAsCreator, defaults: defaults), .joinWithWarning)
    }

    // MARK: - 查詢：同一筆記錄算關係

    private func makeService(_ gateway: FakeFamilyCloudGateway) throws -> CloudKitSyncService {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SameAppleIDJoin-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return CloudKitSyncService(gateway: gateway, outbox: StarEventOutbox(directory: directory),
                                   creatorStore: CreatorSyncStore(directory: directory))
    }

    private func seededGateway(creator: String, me: String?) async throws -> FakeFamilyCloudGateway {
        let gateway = FakeFamilyCloudGateway()
        let family = Family(name: "查到的家庭", parentPIN: "0000")
        let snapshot = FamilySnapshotData(from: family, profiles: [], hiddenChildIds: [])
        await gateway.seedFamilyRecord(name: "family-\(code)", fields: [
            "familyCode": .string(code),
            "dataJSON": .data(try JSONEncoder.snapshotEncoder.encode(snapshot)),
            "updatedAt": .date(Date()),
            "deviceName": .string("_seeded")
        ], creator: creator)
        await gateway.setMe(me)
        return gateway
    }

    func testLookupReportsRelationFromTheSameRecord() async throws {
        // 自己建的記錄伺服器回 __defaultOwner__：直接判成同一人，不問身分。
        let own = try await seededGateway(creator: CKCurrentUserDefaultName, me: "_creator")
        let ownResult = try await makeService(own).lookupFamilyForJoin(code: code)
        XCTAssertEqual(ownResult.relation, .sameAsCreator)
        XCTAssertEqual(ownResult.snapshot.familyName, "查到的家庭")
        let fetches = await own.fetchedNames.filter { $0 == "family-\(code)" }.count
        XCTAssertEqual(fetches, 1, "同一筆記錄算，不多讀一次")
        UserDefaults.standard.removeObject(forKey: FamilyCreatorPin.key(for: code))

        let sameReal = try await seededGateway(creator: "_creator", me: "_creator")
        let sameResult = try await makeService(sameReal).lookupFamilyForJoin(code: code)
        XCTAssertEqual(sameResult.relation, .sameAsCreator, "實名相等")
        XCTAssertEqual(FamilyCreatorPin.pinned(code: code), "_creator", "照舊釘住建立者")
        UserDefaults.standard.removeObject(forKey: FamilyCreatorPin.key(for: code))

        let other = try await seededGateway(creator: "_creator", me: "_member")
        let otherResult = try await makeService(other).lookupFamilyForJoin(code: code)
        XCTAssertEqual(otherResult.relation, .differentFromCreator)
        UserDefaults.standard.removeObject(forKey: FamilyCreatorPin.key(for: code))

        let offline = try await seededGateway(creator: "_creator", me: "_creator")
        await offline.setIdentityFailures(5)
        let offlineResult = try await makeService(offline).lookupFamilyForJoin(code: code)
        XCTAssertEqual(offlineResult.relation, .unknown, "拿不到身分 → unknown（之後照舊加入）")
    }

    // MARK: - 接上

    private func makeContext() throws -> ModelContext {
        let schema = Schema([
            Family.self, UserProfile.self, TaskTemplate.self,
            TaskAssignment.self, TaskInstance.self, Reward.self,
            RewardRedemption.self, StreakRecord.self, Achievement.self,
            LevelDefinition.self, GrowthRecord.self, PenaltyRecord.self,
            DiaryEntry.self,
            TravelTrip.self, TravelPlace.self, TravelPhoto.self,
        ])
        let container = try ModelContainer(
            for: schema, configurations: [ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)])
        addTeardownBlock { _ = container }
        return ModelContext(container)
    }

    private func snapshot(kids: [UUID]) -> FamilySnapshotData {
        let family = Family(name: "查到的家庭", parentPIN: "0000")
        let profiles = kids.map { id -> UserProfile in
            let kid = UserProfile(family: family, name: "K", role: .child, avatarName: "figure.child")
            kid.id = id
            return kid
        }
        return FamilySnapshotData(from: family, profiles: profiles, hiddenChildIds: [])
    }

    @discardableResult
    private func insertFamily(kids: [UUID], in context: ModelContext) throws -> Family {
        let family = Family(name: "到了的家庭", parentPIN: "0000")
        context.insert(family)
        for id in kids {
            let kid = UserProfile(family: family, name: "K", role: .child, avatarName: "figure.child")
            kid.id = id
            context.insert(kid)
        }
        try context.save()
        return family
    }

    func testResolveRules() throws {
        let kid = UUID()
        let context = try makeContext()
        XCTAssertEqual(SameAppleIDJoin.resolveIfArrived(families: [], defaults: defaults), .noPending)

        _ = SameAppleIDJoin.beginWaiting(code: code, snapshot: snapshot(kids: [kid]), defaults: defaults)
        XCTAssertEqual(PendingSameAppleIDJoin.load(in: defaults)?.childIds, [kid])
        XCTAssertEqual(SameAppleIDJoin.resolveIfArrived(families: [], defaults: defaults), .waiting, "鏡射還沒到")

        let shell = try insertFamily(kids: [], in: context)
        XCTAssertEqual(SameAppleIDJoin.resolveIfArrived(families: [shell], defaults: defaults), .waiting,
                       "Family 先到、小孩還沒接上：繼續等，不把空殼當成同一個家庭")

        let stranger = try insertFamily(kids: [UUID()], in: context)
        XCTAssertEqual(SameAppleIDJoin.resolveIfArrived(families: [shell, stranger], defaults: defaults), .notRelated)
        XCTAssertNotNil(PendingSameAppleIDJoin.load(in: defaults), "不相干：等待留著")
        XCTAssertNil(defaults.string(forKey: "familyCode"), "不相干：不寫代碼")

        defaults.set(FamilyRole.member.rawValue, forKey: FamilyRoleStore.key)
        let arrived = try insertFamily(kids: [kid], in: context)
        XCTAssertEqual(SameAppleIDJoin.resolveIfArrived(families: [shell, stranger, arrived], defaults: defaults),
                       .attached(code: code), "任何一份有相同的小孩就接上")
        XCTAssertEqual(defaults.string(forKey: "familyCode"), code)
        XCTAssertNil(FamilyRoleStore.stored(in: defaults), "角色清成 unknown")
        XCTAssertNil(PendingSameAppleIDJoin.load(in: defaults), "等待清掉")
        XCTAssertEqual(SameAppleIDJoin.resolveIfArrived(families: [arrived], defaults: defaults), .noPending)

        // 已經有代碼（別的路接上了）：等待清掉、什麼都不寫。
        _ = SameAppleIDJoin.beginWaiting(code: "OTHERCODE1", snapshot: snapshot(kids: [kid]), defaults: defaults)
        XCTAssertEqual(SameAppleIDJoin.resolveIfArrived(families: [arrived], defaults: defaults), .alreadyLinked)
        XCTAssertEqual(defaults.string(forKey: "familyCode"), code, "不覆寫既有代碼")
        XCTAssertNil(PendingSameAppleIDJoin.load(in: defaults))
    }

    func testResolveWithChildlessSnapshotFollowsRejoinPolicy() throws {
        let context = try makeContext()
        _ = SameAppleIDJoin.beginWaiting(code: code, snapshot: snapshot(kids: []), defaults: defaults)
        let family = try insertFamily(kids: [UUID()], in: context)
        XCTAssertEqual(SameAppleIDJoin.resolveIfArrived(families: [family], defaults: defaults), .attached(code: code),
                       "快照沒有小孩時分不出來，照「重新連結」的規則放行")
    }

    func testRelinkOnlyWhenStoreHasFamily() throws {
        let kid = UUID()
        let context = try makeContext()
        XCTAssertNil(SameAppleIDJoin.relinkIfStoreHasFamily(code: code, snapshot: snapshot(kids: [kid]),
                                                            context: context, defaults: defaults),
                     "store 空 → 照舊建 Family")
        XCTAssertNil(PendingSameAppleIDJoin.load(in: defaults), "照舊建時不留等待")
        try insertFamily(kids: [kid], in: context)
        XCTAssertEqual(SameAppleIDJoin.relinkIfStoreHasFamily(code: code, snapshot: snapshot(kids: [kid]),
                                                              context: context, defaults: defaults),
                       .attached(code: code), "store 已有同一個家庭 → 接上，不建")
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Family>()), 1)
    }

    // MARK: - 文案三語

    func testNewCopyExistsInThreeLanguages() throws {
        var tables: [String: [String: String]] = [:]
        for lang in ["zh-Hant", "en", "ja"] {
            let path = try XCTUnwrap(Bundle.main.path(forResource: lang, ofType: "lproj"), "\(lang).lproj")
            let bundle = try XCTUnwrap(Bundle(path: path))
            let url = try XCTUnwrap(bundle.url(forResource: "Localizable", withExtension: "strings"))
            tables[lang] = try XCTUnwrap(NSDictionary(contentsOf: url) as? [String: String])
        }
        let keys = [
            "「%@」是用這個 Apple ID 建立的家庭",
            "資料會由 iCloud 從這個 Apple ID 的其他裝置帶過來，不需要再加入。資料出現時畫面會自動切換。",
            "建立家庭的那台裝置要打開「啟用 iCloud 同步」；網路慢或照片多時可能要等幾分鐘。",
            "再等等",
            "不等了，在這台建立一份",
            "在這台另外建立一份？",
            "之後 iCloud 帶來原本的資料時，這台會出現兩份家庭資料，需要到「設定」合併。",
            "建立一份",
            "這個家庭是用這個 Apple ID 建立的。加入後請不要在這台打開「啟用 iCloud 同步」，否則會出現兩份家庭資料。",
            "這台裝置剛從 iCloud 載入了另一個家庭的資料，沒有再建立一份。請先查看目前的家庭，或到「設定」確認家庭代碼。",
        ]
        for key in keys {
            for lang in ["zh-Hant", "en", "ja"] {
                XCTAssertFalse((tables[lang]?[key] ?? "").isEmpty, "「\(key)」缺 \(lang)")
            }
        }
        // 執行期的字串（插值與 static var）真的對到上面那幾個 key。
        let zh = tables["zh-Hant"] ?? [:]
        for runtime in [SameAppleIDJoin.waitingMessage, SameAppleIDJoin.waitingFootnote,
                        SameAppleIDJoin.createHereConfirmTitle, SameAppleIDJoin.createHereConfirmMessage,
                        SameAppleIDJoin.joinWithICloudOffWarning, SameAppleIDJoin.unrelatedFamilyInStoreMessage] {
            XCTAssertTrue(zh.values.contains(runtime) || tables.values.contains { $0.values.contains(runtime) },
                          "「\(runtime)」在多語表裡")
        }
        XCTAssertTrue(SameAppleIDJoin.waitingTitle(familyName: "測試家").contains("測試家"))
    }

    // MARK: - 審查 P2-3：快照裡的小孩全部到齊才接上

    func testResolveWaitsUntilEverySnapshotChildArrived() throws {
        let first = UUID(), second = UUID()
        let context = try makeContext()
        _ = SameAppleIDJoin.beginWaiting(code: code, snapshot: snapshot(kids: [first, second]), defaults: defaults)
        let family = try insertFamily(kids: [first], in: context)
        XCTAssertEqual(SameAppleIDJoin.resolveIfArrived(families: [family], defaults: defaults), .waiting,
                       "只接上部分小孩：繼續等（接上代碼後第一輪同步會把還沒到的小孩新建成第二列）")
        XCTAssertNil(defaults.string(forKey: "familyCode"), "還沒到齊不寫代碼")
        XCTAssertNotNil(PendingSameAppleIDJoin.load(in: defaults), "等待留著")

        let late = UserProfile(family: family, name: "K2", role: .child, avatarName: "figure.child")
        late.id = second
        context.insert(late)
        try context.save()
        XCTAssertEqual(SameAppleIDJoin.resolveIfArrived(families: [family], defaults: defaults), .attached(code: code),
                       "全部到齊（分在不同的 Family 也算）才接上")
    }

    func testRelinkWaitsWhileMirrorIsPartial() throws {
        let first = UUID(), second = UUID()
        let context = try makeContext()
        try insertFamily(kids: [first], in: context)
        XCTAssertEqual(SameAppleIDJoin.relinkIfStoreHasFamily(code: code, snapshot: snapshot(kids: [first, second]),
                                                              context: context, defaults: defaults),
                       .waiting, "按［加入家庭］時鏡射只到一半：不建、也不接，進等待")
        XCTAssertNil(defaults.string(forKey: "familyCode"))
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Family>()), 1)
    }

    // MARK: - 審查 P3-10：「另一個家庭」的原因跟著等待狀態走

    func testUnrelatedArrivalLeavesANoticeOnThePending() throws {
        let kid = UUID()
        let context = try makeContext()
        XCTAssertNil(SameAppleIDJoin.pendingNotice(defaults: defaults), "沒有在等")
        _ = SameAppleIDJoin.beginWaiting(code: code, snapshot: snapshot(kids: [kid]), defaults: defaults)
        XCTAssertNil(SameAppleIDJoin.pendingNotice(defaults: defaults), "還在等、沒有不相干的家庭")
        let stranger = try insertFamily(kids: [UUID()], in: context)
        XCTAssertEqual(SameAppleIDJoin.resolveIfArrived(families: [stranger], defaults: defaults), .notRelated)
        XCTAssertEqual(SameAppleIDJoin.pendingNotice(defaults: defaults), SameAppleIDJoin.unrelatedFamilyInStoreMessage,
                       "換頁之後還講得出原因")
        let arrived = try insertFamily(kids: [kid], in: context)
        XCTAssertEqual(SameAppleIDJoin.resolveIfArrived(families: [stranger, arrived], defaults: defaults),
                       .attached(code: code))
        XCTAssertNil(SameAppleIDJoin.pendingNotice(defaults: defaults), "接上之後原因跟著清掉")
    }

    // MARK: - 審查 P3-7：畫面接線（原始碼掃描，比照 FamilyLifecycleTests）

    private func source(_ relativePath: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        guard let text = try? String(contentsOf: root.appendingPathComponent(relativePath), encoding: .utf8) else {
            throw XCTSkip("讀不到原始碼 \(relativePath)")
        }
        return text
    }

    private func body(from marker: String, to end: String, in text: String) throws -> Substring {
        let start = try XCTUnwrap(text.range(of: marker), marker)
        let rest = text[start.upperBound...]
        let stop = rest.range(of: end)?.lowerBound ?? rest.endIndex
        return rest[..<stop]
    }

    func testOnboardingAndContentViewAreWiredToTheGuard() throws {
        let onboarding = try source("KidHabitTracker/Views/Launch/ProfilePickerView.swift")
        let search = try body(from: "private func searchFamily(", to: "\n    private func ", in: onboarding)
        XCTAssertTrue(search.contains("lookupFamilyForJoin(code:"), "查代碼用 lookupFamilyForJoin（同一筆記錄判斷 Apple ID）")
        XCTAssertFalse(search.contains("fetchSnapshot(code:"), "不再只查快照")
        XCTAssertTrue(search.contains("SameAppleIDJoinPolicy.decide("))
        let join = try body(from: "private func joinFamily(", to: "\n    private func ", in: onboarding)
        let relink = try XCTUnwrap(join.range(of: "SameAppleIDJoin.relinkIfStoreHasFamily("), "joinFamily 先再檢查 store")
        let create = try XCTUnwrap(join.range(of: "Family(name:"), "joinFamily 建 Family")
        XCTAssertLessThan(relink.lowerBound, create.lowerBound, "再檢查在建 Family 之前")
        let app = try source("KidHabitTracker/App/KidHabitTrackerApp.swift")
        XCTAssertTrue(app.contains(".modifier(PendingSameAppleIDJoinResolver("), "ContentView 掛了接上的 resolver")
    }
}
