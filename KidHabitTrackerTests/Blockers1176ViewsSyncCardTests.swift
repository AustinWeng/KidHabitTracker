import SwiftData
import XCTest
@testable import KidHabitTracker

/// 1.17.6 C-P1-2：§4.8「星星對不上」卡的兩個動作（［加進家庭］／［以家庭資料為準］）要寫到
/// 「目前的那一列」（`liveRow`），不能寫到合併後留下的孤兒列（`family == nil`、同 id、`@Query` 排在前面）。
@MainActor
final class Blockers1176ViewsSyncCardTests: XCTestCase {

    private let code = "BLK1176C01"
    private let creator = "_creator_A"
    private let epoch = "ep-1"

    private var container: ModelContainer!
    private var context: ModelContext { container.mainContext }
    private var directory: URL!
    private var outbox: StarEventOutbox!
    private var store: CreatorSyncStore!
    private var savedDefaults: [String: Any?] = [:]
    private var touchedKeys: [String] {
        ["familyCode",
         UnexplainedStarStore.key(code: code),
         SelfWrittenStars.key(code: code),
         StarSiblingWriters.key(code: code)]
    }

    override func setUp() async throws {
        let defaults = UserDefaults.standard
        savedDefaults = Dictionary(uniqueKeysWithValues: touchedKeys.map { ($0, defaults.object(forKey: $0)) })
        for key in touchedKeys { defaults.removeObject(forKey: key) }
        defaults.set(code, forKey: "familyCode")
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("Blockers1176ViewsSyncCardTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        outbox = StarEventOutbox(directory: directory)
        store = CreatorSyncStore(directory: directory)
        StarEventRecorder.shared.configure(outbox: outbox)
        StarEventRecorder.shared.deactivate(code: code)
        container = try ModelContainer(
            for: Schema([Family.self, UserProfile.self, TaskTemplate.self, TaskAssignment.self, TaskInstance.self,
                         Reward.self, RewardRedemption.self, StreakRecord.self, Achievement.self,
                         LevelDefinition.self, GrowthRecord.self, PenaltyRecord.self, DiaryEntry.self]),
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)]
        )
    }

    override func tearDown() async throws {
        StarEventRecorder.shared.deactivate(code: code)
        StarEventRecorder.shared.configure(outbox: .default(), defaults: .standard)
        let defaults = UserDefaults.standard
        for (key, value) in savedDefaults {
            if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
        }
        savedDefaults = [:]
        if let directory { try? FileManager.default.removeItem(at: directory) }
        container = nil
    }

    /// 孤兒列（合併輸家：`family = nil`、星星維持合併前的值）排在前面，活的那一列在後面。
    private func orphanAndLive(orphanStars: Int, liveStars: Int) throws -> (family: Family, orphan: UserProfile, live: UserProfile) {
        let family = Family(name: "測試家庭", parentPIN: "0000")
        context.insert(family)
        let id = UUID()
        let orphan = UserProfile(family: family, name: "小倢", role: .child, avatarName: "figure.child")
        orphan.id = id
        orphan.currentStars = orphanStars
        orphan.totalStarsEarned = orphanStars + 10
        orphan.starsUpdatedAt = Date(timeIntervalSince1970: 1_700_000_500)
        context.insert(orphan)
        let live = UserProfile(family: family, name: "小倢", role: .child, avatarName: "figure.child")
        live.id = id
        live.currentStars = liveStars
        live.totalStarsEarned = liveStars + 10
        live.starsUpdatedAt = Date(timeIntervalSince1970: 1_700_000_100)
        context.insert(live)
        try context.save()
        orphan.family = nil
        try context.save()
        return (family, orphan, live)
    }

    func testAdoptCanonicalWritesLiveRowNotOrphan() throws {
        let w = try orphanAndLive(orphanStars: 8, liveStars: 6)
        let target = StarsValue(currentStars: 3, totalStarsEarned: 13,
                                starsUpdatedAt: Date(timeIntervalSince1970: 1_700_000_900))
        let diff = UnexplainedStarDiff(childId: w.live.id, firstSeenAt: Date().addingTimeInterval(-3_600),
                                       successfulReadsSince: 2,
                                       localValue: StarsValue(currentStars: 6, totalStarsEarned: 16),
                                       canonicalPlusPending: target)
        UnexplainedStarStore.save([w.live.id: diff], code: code)

        let service = CloudKitSyncService(gateway: FakeFamilyCloudGateway(), outbox: outbox, creatorStore: store)
        let proof = try XCTUnwrap(ParentPINProof.verify(pin: "0000", family: w.family))
        XCTAssertTrue(service.adoptCanonicalStars(childId: w.live.id, code: code, profiles: [w.orphan, w.live],
                                                  context: context, proof: proof))
        XCTAssertEqual(w.live.currentStars, 3, "［以家庭資料為準］寫到活的那一列")
        XCTAssertEqual(w.live.totalStarsEarned, 13)
        XCTAssertEqual(w.orphan.currentStars, 8, "孤兒列不動")
        XCTAssertEqual(w.orphan.totalStarsEarned, 18)
    }

    func testAddToFamilyUsesLiveRowForTheDelta() throws {
        let w = try orphanAndLive(orphanStars: 8, liveStars: 5)
        SelfWrittenStars.record([w.live.id: StarsValue(currentStars: 3, totalStarsEarned: 13,
                                                       starsUpdatedAt: Date(timeIntervalSince1970: 1_700_000_000))],
                                code: code)
        let diff = UnexplainedStarDiff(childId: w.live.id, firstSeenAt: Date().addingTimeInterval(-3_600),
                                       successfulReadsSince: 2,
                                       localValue: StarsValue(currentStars: 5, totalStarsEarned: 15),
                                       canonicalPlusPending: StarsValue(currentStars: 3, totalStarsEarned: 13))
        UnexplainedStarStore.save([w.live.id: diff], code: code)
        StarEventRecorder.shared.activate(StarEventRecorder.Session(code: code, epoch: epoch, by: creator))

        let service = CloudKitSyncService(gateway: FakeFamilyCloudGateway(), outbox: outbox, creatorStore: store)
        let proof = try XCTUnwrap(ParentPINProof.verify(pin: "0000", family: w.family))
        XCTAssertTrue(service.addUnexplainedDiffToFamily(childId: w.live.id, code: code,
                                                         profiles: [w.orphan, w.live], proof: proof))
        let events = outbox.committedEvents(code: code)
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.dCur, 2, "差額用活的那一列算（5 − 3），不是孤兒列的 8 − 3")
        XCTAssertEqual(events.first?.dTot, 2)
        XCTAssertEqual(SelfWrittenStars.load(code: code)[w.live.id], StarsValue(of: w.live),
                       "出處記活的那一列")
        XCTAssertEqual(w.orphan.currentStars, 8, "孤兒列不動")
    }
}
