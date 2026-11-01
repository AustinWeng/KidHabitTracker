import SwiftData
import XCTest
@testable import KidHabitTracker

/// 1.17.4 D2-1／D2-2：偵測與保留誰（純函式，只看列內容）。
@MainActor
final class DuplicateFamilyDetectorTests: XCTestCase {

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
    private func kid(_ family: Family, id: UUID = UUID(), name: String = "小倢", created: TimeInterval = 0,
                     updated: TimeInterval? = nil, photo: Bool = false, stars: Int = 0) -> UserProfile {
        let k = UserProfile(family: family, name: name, role: .child, avatarName: "figure.child")
        k.id = id
        k.createdAt = base.addingTimeInterval(created)
        k.updatedAt = base.addingTimeInterval(updated ?? created)
        k.avatarImageData = photo ? Data([1]) : nil
        k.currentStars = stars
        k.totalStarsEarned = stars
        context.insert(k)
        return k
    }

    // MARK: - 群組

    func testFamiliesSharingAChildIdFormOneGroup() throws {
        let k = UUID()
        let original = family(0)
        let joined = family(600)
        let unrelated = family(1_200)
        let shell = family(-600)
        kid(original, id: k)
        kid(joined, id: k, created: 600)
        kid(unrelated, name: "別人家")
        try context.save()
        let scan = DuplicateFamilyDetector.scan(families: [unrelated, joined, shell, original])
        XCTAssertEqual(Set(scan.familyGroup.map(\.id)), [original.id, joined.id], "只有小孩 id 有交集的同群；空殼與無關的不算")
        XCTAssertTrue(scan.familyGroup.first === original, "群組第一個＝保留 Family（primary 規則）")
        XCTAssertEqual(scan.duplicateChildren.map(\.childId), [k])
        XCTAssertTrue(scan.needsMerge)
    }

    func testSingleFamilyWithoutDuplicatesNeedsNothing() throws {
        let f = family(0)
        kid(f)
        kid(f, name: "沛沛")
        try context.save()
        let scan = DuplicateFamilyDetector.scan(families: [f])
        XCTAssertFalse(scan.needsMerge)
        XCTAssertNil(DuplicateMergePlan.make(scan: scan))
    }

    func testSameIdInsideOneFamilyIsDetected() throws {
        let f = family(0)
        let k = UUID()
        kid(f, id: k)
        kid(f, id: k, created: 60)
        try context.save()
        let scan = DuplicateFamilyDetector.scan(families: [f])
        XCTAssertFalse(scan.hasMultipleFamilies)
        XCTAssertEqual(scan.duplicateChildren.first?.rows.count, 2)
    }

    func testSameNameDifferentIdIsReportedOnlyWithContent() throws {
        let f = family(0)
        kid(f, name: "哥哥", stars: 3)
        kid(f, name: "哥哥", created: 60, stars: 5)
        kid(f, name: "弟弟", stars: 1)
        kid(f, name: "弟弟", created: 60)          // 沒有內容
        try context.save()
        let scan = DuplicateFamilyDetector.scan(families: [f])
        XCTAssertEqual(scan.sameNameDifferentId.map(\.name), ["哥哥"], "兩列都有內容才報告")
        XCTAssertFalse(scan.needsMerge, "同名不同 id 只報告、不合併")
    }

    // MARK: - 保留誰

    func testKeeperIsEarliestCreated() throws {
        let f = family(0)
        let k = UUID()
        let late = kid(f, id: k, created: 60, photo: true)
        let early = kid(f, id: k, created: 0)
        try context.save()
        XCTAssertTrue(DuplicateFamilyDetector.keeperRow([late, early]) === early, "createdAt 最早（不看照片）")
        XCTAssertTrue(DuplicateFamilyDetector.keeperRow([early, late]) === early)
    }

    func testKeeperTieBreaksUpdatedThenPhotoThenName() throws {
        let f = family(0)
        let k = UUID()
        let a = kid(f, id: k, updated: 30)
        let b = kid(f, id: k, updated: 10)
        XCTAssertTrue(DuplicateFamilyDetector.keeperRow([a, b]) === b, "updatedAt 最早")
        let c = kid(f, id: k, updated: 10, photo: true)
        XCTAssertTrue(DuplicateFamilyDetector.keeperRow([b, c]) === c, "有照片")
        let d = kid(f, id: k, name: "A", updated: 10)
        XCTAssertTrue(DuplicateFamilyDetector.keeperRow([b, d]) === d, "名字")
        let e = kid(f, id: k, updated: 10)
        XCTAssertNil(DuplicateFamilyDetector.keeperRow([b, e]), "全部相同就不選")
    }

    func testDefaultStarsRowIsNewestStarsClock() throws {
        let f = family(0)
        let k = UUID()
        let a = kid(f, id: k, stars: 10)
        a.starsUpdatedAt = base.addingTimeInterval(100)
        let b = kid(f, id: k, created: 60, stars: 7)
        b.starsUpdatedAt = base.addingTimeInterval(50)
        XCTAssertTrue(DuplicateFamilyDetector.defaultStarsRow([b, a]) === a)
        let plan = try XCTUnwrap(DuplicateMergePlan.make(scan: DuplicateFamilyDetector.scan(families: [f])))
        XCTAssertEqual(plan.children.first?.defaultStars, DuplicateStarChoice(currentStars: 10, totalStarsEarned: 10))
    }

    func testPINAcceptsAnyFamilyInTheGroup() throws {
        let k = UUID()
        let original = family(0, pin: "1111")
        let joined = family(600, pin: "2222")
        kid(original, id: k)
        kid(joined, id: k, created: 600)
        try context.save()
        let plan = try XCTUnwrap(DuplicateMergePlan.make(scan: DuplicateFamilyDetector.scan(families: [original, joined])))
        // 憑證只在 PIN 閘門鑄造（合併卡把 loserFamilies 當 alsoAccept 交給閘門）；這裡只看計畫交出去的家庭。
        XCTAssertTrue(plan.familiesForPIN.contains { $0 === original })
        XCTAssertTrue(plan.familiesForPIN.contains { $0 === joined }, "iPad 加入時另設的密碼也接受")
        XCTAssertTrue(plan.loserFamilies.contains { $0 === joined })
    }

    func testRelationsAreEmpty() throws {
        let f = family(0)
        let k = kid(f)
        try context.save()
        XCTAssertTrue(DuplicateFamilyDetector.relationsAreEmpty(k))
        context.insert(DiaryEntry(child: k, text: "日記"))
        try context.save()
        XCTAssertFalse(DuplicateFamilyDetector.relationsAreEmpty(k), "日記也算關係")
    }

    // MARK: - 文案

    /// D3 合併卡的文案三語都在（key＝zh-Hant 原文）。
    func testMergeCardCopyExistsInThreeLanguages() throws {
        for lang in ["zh-Hant", "en", "ja"] {
            let path = try XCTUnwrap(Bundle.main.path(forResource: lang, ofType: "lproj"), "\(lang).lproj")
            let bundle = try XCTUnwrap(Bundle(path: path))
            let url = try XCTUnwrap(bundle.url(forResource: "Localizable", withExtension: "strings"))
            let table = try XCTUnwrap(NSDictionary(contentsOf: url) as? [String: String])
            for key in DuplicateMergeCopy.allKeys {
                XCTAssertFalse((table[key] ?? "").isEmpty, "「\(key)」缺 \(lang)")
            }
        }
        XCTAssertEqual(DuplicateMergeError.backupFailed("x").errorDescription,
                       DuplicateMergeCopy.text(DuplicateMergeCopy.backupFailedKey))
    }

    func testBannerTextNamesTheChildren() throws {
        let k = UUID()
        let original = family(0)
        let joined = family(600)
        kid(original, id: k, name: "哥哥")
        kid(joined, id: k, name: "哥哥", created: 600)
        try context.save()
        let text = try XCTUnwrap(DuplicateMergeCopy.bannerText(for: DuplicateFamilyDetector.scan(families: [original, joined])))
        XCTAssertTrue(text.contains("哥哥"))
        XCTAssertTrue(text.contains("2"))
        XCTAssertNil(DuplicateMergeCopy.bannerText(for: .empty))
    }
}
