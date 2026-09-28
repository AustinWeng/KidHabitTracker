import XCTest
import SwiftData
@testable import KidHabitTracker

/// 1.17：列出小孩的共同順序（`sortedInFamilyOrder`）——依建立時間，同一時間再比 id。
///
/// 起因：`@Query` 沒有排序，順序是資料庫的列順序；同一次存檔插入的幾筆（新手引導一次建好幾個
/// 小孩、加入家庭時合併快照、匯入、iCloud 鏡射）列順序不固定。示範資料重種 6 次，設定頁的小孩
/// 順序兩種都出現過。
@MainActor
final class ChildFamilyOrderTests: XCTestCase {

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

    private let anchor = Date(timeIntervalSince1970: 1_790_000_000)

    func testOrdersByCreationTimeWhateverTheStoreOrder() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let family = Family(name: "家", parentPIN: "0000")
        context.insert(family)
        let elder = UserProfile(family: family, name: "阿倢", role: .child, avatarName: "star.fill")
        elder.createdAt = anchor
        let younger = UserProfile(family: family, name: "沛沛", role: .child, avatarName: "star.fill")
        younger.createdAt = anchor.addingTimeInterval(60)
        let third = UserProfile(family: family, name: "小宇", role: .child, avatarName: "star.fill")
        third.createdAt = anchor.addingTimeInterval(120)
        // 插入（＝資料庫列）順序故意和建立時間相反。
        for child in [third, younger, elder] { context.insert(child) }
        try context.save()

        let fetched = try context.fetch(FetchDescriptor<UserProfile>()).filter { $0.role == .child }
        XCTAssertEqual(fetched.sortedInFamilyOrder().map(\.name), ["阿倢", "沛沛", "小宇"])
        // 不管輸入怎麼排，結果都一樣。
        XCTAssertEqual([younger, third, elder].sortedInFamilyOrder().map(\.name), ["阿倢", "沛沛", "小宇"])
        XCTAssertEqual([third, elder, younger].sortedInFamilyOrder().map(\.name), ["阿倢", "沛沛", "小宇"])
    }

    /// 同一時間建立（例如舊版升上來時補的預設值）再比 id：名字可以改、也可能重複，id 不會變。
    func testSameCreationTimeFallsBackToId() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let family = Family(name: "家", parentPIN: "0000")
        context.insert(family)
        let a = UserProfile(family: family, name: "同名", role: .child, avatarName: "star.fill")
        let b = UserProfile(family: family, name: "同名", role: .child, avatarName: "star.fill")
        a.id = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!
        b.id = UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!
        a.createdAt = anchor
        b.createdAt = anchor
        context.insert(b)
        context.insert(a)

        XCTAssertEqual([b, a].sortedInFamilyOrder().map(\.id), [a.id, b.id])
        XCTAssertEqual([a, b].sortedInFamilyOrder().map(\.id), [a.id, b.id])
        // 改名不影響順序。
        b.name = "改過的名字"
        XCTAssertEqual([b, a].sortedInFamilyOrder().map(\.id), [a.id, b.id])
    }

    /// 旅行的參與者勾選清單用同一個順序（原本就是 createdAt → id，改成共用函式後不變）。
    func testTravelParticipantPickerUsesTheSameOrder() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let family = Family(name: "家", parentPIN: "0000")
        context.insert(family)
        let parent = UserProfile(family: family, name: "爸爸", role: .parent, avatarName: "person.fill")
        let elder = UserProfile(family: family, name: "阿倢", role: .child, avatarName: "star.fill")
        elder.createdAt = anchor
        let younger = UserProfile(family: family, name: "沛沛", role: .child, avatarName: "star.fill")
        younger.createdAt = anchor.addingTimeInterval(60)
        for profile in [younger, parent, elder] { context.insert(profile) }

        let picked = TravelTripFormSheet.children(from: [younger, parent, elder])
        XCTAssertEqual(picked.map(\.name), ["阿倢", "沛沛"])
        XCTAssertEqual(picked.map(\.id), [younger, elder].sortedInFamilyOrder().map(\.id))
    }
}
