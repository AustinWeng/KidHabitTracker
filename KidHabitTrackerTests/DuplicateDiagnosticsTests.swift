import XCTest
import SwiftData
@testable import KidHabitTracker

/// 1.17.4 L1：重複家庭資料診斷列（`DuplicateDiagnostics`，只讀不寫）。
///
/// 規則：同 id 的小孩列（可跨 Family）、同名不同 id 的小孩分開數；同 id 多列不算進同名；
/// 家長列不算；名字比對去頭尾空白、不分大小寫與全半形；排序決定性（插入順序不影響結果）。
@MainActor
final class DuplicateDiagnosticsTests: XCTestCase {

    private let famA = UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000001")!
    private let famB = UUID(uuidString: "BBBBBBBB-0000-0000-0000-000000000002")!
    private let joseph = UUID(uuidString: "11111111-0000-0000-0000-000000000001")!
    private let ethan = UUID(uuidString: "22222222-0000-0000-0000-000000000002")!
    private let other = UUID(uuidString: "33333333-0000-0000-0000-000000000003")!

    // MARK: - 純函式

    func testNoRowsNoDuplicates() {
        let summary = DuplicateDiagnostics.summary(familyCount: 1, rows: [])
        XCTAssertEqual(summary.familyCount, 1)
        XCTAssertTrue(summary.childrenWithSameId.isEmpty)
        XCTAssertTrue(summary.childrenWithSameName.isEmpty)
        XCTAssertFalse(summary.hasChildDuplicates)
        XCTAssertEqual(summary.duplicatedChildCount, 0)
    }

    /// 事故形狀（假設 1）：同一個 Joseph id 三列、分屬兩個 Family；Ethan 兩列。
    func testSameIdAcrossFamiliesIsCountedOncePerId() {
        let rows = [
            row(famA, joseph, "Joseph", photo: true),
            row(famB, joseph, "Joseph"),
            row(famA, joseph, "Joseph"),
            row(famA, ethan, "Ethan", photo: true),
            row(famB, ethan, "Ethan"),
        ]
        let summary = DuplicateDiagnostics.summary(familyCount: 2, rows: rows)
        XCTAssertEqual(summary.childrenWithSameId, [
            .init(id: joseph, count: 3),
            .init(id: ethan, count: 2),
        ])
        // 同 id 多列只算一個 id，不會變成「同名不同 id」。
        XCTAssertTrue(summary.childrenWithSameName.isEmpty)
        XCTAssertEqual(summary.duplicatedChildCount, 2)
        XCTAssertEqual(summary.sameIdCopyCount, 5)
        XCTAssertEqual(summary.sameNameChildCount, 0)
    }

    func testSameNameDifferentIdIsReportedSeparately() {
        let rows = [
            row(famA, joseph, "Joseph"),
            row(famB, other, " joseph "),   // 去頭尾空白、不分大小寫
            row(famA, ethan, "Ethan"),
        ]
        let summary = DuplicateDiagnostics.summary(familyCount: 2, rows: rows)
        XCTAssertTrue(summary.childrenWithSameId.isEmpty)
        XCTAssertEqual(summary.childrenWithSameName, [.init(name: "Joseph", count: 2)])
        XCTAssertEqual(summary.duplicatedChildCount, 2)
        XCTAssertEqual(summary.sameNameChildCount, 2)
    }

    func testFullWidthNameMatchesHalfWidth() {
        let rows = [
            row(famA, joseph, "Ｊｏｓｅｐｈ"),
            row(famA, other, "Joseph"),
        ]
        let summary = DuplicateDiagnostics.summary(familyCount: 1, rows: rows)
        XCTAssertEqual(summary.childrenWithSameName.map(\.count), [2])
    }

    func testMixedSameIdAndSameNameCountsDistinctIds() {
        // Joseph(J) 兩列＋另一個 id 也叫 Joseph → 同 id 2 份、同名 2 位、牽涉 2 個 id。
        let rows = [
            row(famA, joseph, "Joseph"),
            row(famB, joseph, "Joseph"),
            row(famB, other, "Joseph"),
        ]
        let summary = DuplicateDiagnostics.summary(familyCount: 2, rows: rows)
        XCTAssertEqual(summary.childrenWithSameId, [.init(id: joseph, count: 2)])
        XCTAssertEqual(summary.childrenWithSameName, [.init(name: "Joseph", count: 2)])
        XCTAssertEqual(summary.duplicatedChildCount, 2)
    }

    func testEmptyNamesAreIgnoredForSameName() {
        let rows = [row(famA, joseph, ""), row(famA, other, "  ")]
        let summary = DuplicateDiagnostics.summary(familyCount: 1, rows: rows)
        XCTAssertTrue(summary.childrenWithSameName.isEmpty)
        XCTAssertFalse(summary.hasChildDuplicates)
    }

    func testResultIsIndependentOfRowOrder() {
        let rows = [
            row(famA, joseph, "Joseph"), row(famB, joseph, "Joseph"),
            row(famA, ethan, "Ethan"), row(famB, ethan, "Ethan"),
            row(famA, other, "Ethan"),
        ]
        let forward = DuplicateDiagnostics.summary(familyCount: 2, rows: rows)
        let backward = DuplicateDiagnostics.summary(familyCount: 2, rows: rows.reversed())
        XCTAssertEqual(forward, backward)
    }

    // MARK: - 顯示文字

    func testDisplayLineWithoutDuplicates() {
        let summary = DuplicateDiagnostics.summary(familyCount: 1, rows: [row(famA, joseph, "Joseph")])
        XCTAssertEqual(DuplicateDiagnostics.displayLine(summary), String(localized: "沒有重複的家庭資料"))
    }

    /// 家庭資料超過一份時，小孩沒有重複也照實寫出份數。
    func testDisplayLineShowsFamilyCountWhenMoreThanOneFamily() {
        let summary = DuplicateDiagnostics.summary(familyCount: 2, rows: [row(famA, joseph, "Joseph")])
        let line = DuplicateDiagnostics.displayLine(summary)
        XCTAssertNotEqual(line, String(localized: "沒有重複的家庭資料"))
        XCTAssertTrue(line.contains("2"), line)
    }

    func testDisplayLineCarriesAllFourNumbers() {
        let rows = [
            row(famA, joseph, "Joseph"), row(famB, joseph, "Joseph"), row(famB, joseph, "Joseph"),
            row(famA, ethan, "Ethan"), row(famB, other, "Ethan"),
        ]
        let summary = DuplicateDiagnostics.summary(familyCount: 2, rows: rows)
        // N=2、M=3（joseph、ethan、other）、K=3、J=2
        let expected = String(format: Self.zhHantFormat(), 2, 3, 3, 2)
        if Locale.current.language.languageCode?.identifier == "zh" {
            XCTAssertEqual(DuplicateDiagnostics.displayLine(summary), expected)
        }
        XCTAssertEqual(summary.duplicatedChildCount, 3)
        XCTAssertEqual(summary.sameIdCopyCount, 3)
        XCTAssertEqual(summary.sameNameChildCount, 2)
    }

    func testCopyExistsInThreeLanguages() throws {
        for key in [DuplicateDiagnostics.summaryLineKey, DuplicateDiagnostics.noDuplicatesKey] {
            for lang in ["zh-Hant", "en", "ja"] {
                let path = try XCTUnwrap(Bundle.main.path(forResource: lang, ofType: "lproj"), "\(lang).lproj missing")
                let bundle = try XCTUnwrap(Bundle(path: path))
                let url = try XCTUnwrap(bundle.url(forResource: "Localizable", withExtension: "strings"))
                let table = try XCTUnwrap(NSDictionary(contentsOf: url) as? [String: String])
                let value = table[key] ?? ""
                XCTAssertFalse(value.isEmpty, "key「\(key)」缺 \(lang)")
                if key == DuplicateDiagnostics.summaryLineKey {
                    XCTAssertEqual(value.components(separatedBy: "%lld").count - 1, 4, "\(lang) 要有四個 %lld")
                }
            }
        }
    }

    // MARK: - 同步實驗室 token

    func testLabTokensDoNotContainNames() {
        let rows = [
            row(famA, joseph, "Joseph", photo: true), row(famB, joseph, "Joseph"), row(famA, joseph, "Joseph"),
            row(famA, ethan, "Ethan"), row(famB, other, "Ethan"),
        ]
        let tokens = DuplicateDiagnostics.labTokens(familyCount: 2, rows: rows)
        XCTAssertEqual(tokens.first, "families=2 childRows=5")
        XCTAssertTrue(tokens.contains("dupId=11111111 rows=3 families=2 photos=1"), "\(tokens)")
        XCTAssertTrue(tokens.contains("dupName ids=2"), "\(tokens)")
        XCTAssertFalse(tokens.joined().contains("Joseph"))
        XCTAssertFalse(tokens.joined().contains("Ethan"))
    }

    // MARK: - 從 SwiftData 的 Family 列讀

    func testSummaryFromFamiliesSkipsParentsAndCrossesFamilies() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let phoneFamily = Family(name: "家", parentPIN: "0000")
        let ipadFamily = Family(name: "家", parentPIN: "1111")
        context.insert(phoneFamily)
        context.insert(ipadFamily)
        let original = UserProfile(family: phoneFamily, name: "Joseph", role: .child, avatarName: "star")
        original.id = joseph
        original.avatarImageData = Data([0x01])
        let joinCopy = UserProfile(family: ipadFamily, name: "Joseph", role: .child, avatarName: "star")
        joinCopy.id = joseph
        // 兩個 Family 各一位家長，名字相同也不算（家長不列入）。
        let parentA = UserProfile(family: phoneFamily, name: "Parent", role: .parent, avatarName: "person.fill")
        let parentB = UserProfile(family: ipadFamily, name: "Parent", role: .parent, avatarName: "person.fill")
        for p in [original, joinCopy, parentA, parentB] { context.insert(p) }
        try context.save()

        let families = try context.fetch(FetchDescriptor<Family>())
        let summary = DuplicateDiagnostics.summary(families: families)
        XCTAssertEqual(summary.familyCount, 2)
        XCTAssertEqual(summary.childrenWithSameId, [.init(id: joseph, count: 2)])
        XCTAssertTrue(summary.childrenWithSameName.isEmpty)

        let rows = DuplicateDiagnostics.rows(families: families)
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows.filter(\.hasPhoto).count, 1)
    }

    // MARK: - 輔助

    private func row(_ family: UUID, _ id: UUID, _ name: String, photo: Bool = false) -> DuplicateDiagnostics.ChildRow {
        .init(familyId: family, childId: id, name: name, hasPhoto: photo)
    }

    private static func zhHantFormat() -> String {
        DuplicateDiagnostics.summaryLineKey
    }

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
}
