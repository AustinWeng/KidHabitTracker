import XCTest
import SwiftData
@testable import KidHabitTracker

/// 1.17：列出獎勵的共同順序（`sortedInCatalogOrder`）——sortOrder、星數，同星數再比建立時間，
/// 建立時間也相同再比 id。
///
/// 起因：`@Query(sort: [sortOrder, cost])` 對同星數的獎勵沒有規定順序，照資料庫列順序出來；
/// 預設的「選晚餐菜色」「晚睡 15 分鐘」都是 15 星，1.17 商店截圖 iPad 的中文、日文版和
/// 其他四組順序相反。小孩的獎勵商店、家長的獎勵目錄與封存頁現在都用同一個排序。
@MainActor
final class RewardCatalogOrderTests: XCTestCase {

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

    private func reward(_ family: Family, _ title: String, cost: Int, sortOrder: Int = 0,
                        createdAt: Date, id: String? = nil) -> Reward {
        let r = Reward(family: family, title: title, iconName: "gift.fill", cost: cost,
                       tier: .small, sortOrder: sortOrder)
        r.createdAt = createdAt
        if let id { r.id = UUID(uuidString: id)! }
        return r
    }

    /// 同星數依建立時間；資料庫列順序（插入順序）故意和建立時間相反。
    func testSameCostOrdersByCreationTimeWhateverTheStoreOrder() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let family = Family(name: "家", parentPIN: "0000")
        context.insert(family)
        let tv = reward(family, "電視", cost: 10, createdAt: anchor)
        let dinner = reward(family, "選晚餐菜色", cost: 15, createdAt: anchor.addingTimeInterval(1))
        let stayUp = reward(family, "晚睡 15 分鐘", cost: 15, createdAt: anchor.addingTimeInterval(2))
        let book = reward(family, "買一本新書", cost: 30, createdAt: anchor.addingTimeInterval(3))
        for r in [book, stayUp, dinner, tv] { context.insert(r) }
        try context.save()

        // 和畫面上的 @Query 同一組排序鍵，再交給共同排序。
        let fetched = try context.fetch(FetchDescriptor<Reward>(
            sortBy: [SortDescriptor(\.sortOrder), SortDescriptor(\.cost)]
        ))
        let expected = ["電視", "選晚餐菜色", "晚睡 15 分鐘", "買一本新書"]
        XCTAssertEqual(fetched.sortedInCatalogOrder().map(\.title), expected)
        // 不管輸入怎麼排，結果都一樣。
        XCTAssertEqual([stayUp, book, tv, dinner].sortedInCatalogOrder().map(\.title), expected)
        XCTAssertEqual([book, dinner, stayUp, tv].sortedInCatalogOrder().map(\.title), expected)
    }

    /// 負向對照：只比 (sortOrder, cost) 的穩定排序會把同星數的兩筆留在輸入順序——
    /// 兩種輸入順序得到兩種結果；共同排序兩次都一樣。
    func testSortOrderAndCostAloneLeaveTiesToInputOrder() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let family = Family(name: "家", parentPIN: "0000")
        context.insert(family)
        let dinner = reward(family, "選晚餐菜色", cost: 15, createdAt: anchor)
        let stayUp = reward(family, "晚睡 15 分鐘", cost: 15, createdAt: anchor.addingTimeInterval(1))

        func oldKeys(_ input: [Reward]) -> [String] {
            // 穩定排序，模擬 @Query 對同鍵值不保證順序（跟著列順序走）。
            input.enumerated().sorted {
                ($0.element.sortOrder, $0.element.cost, $0.offset)
                    < ($1.element.sortOrder, $1.element.cost, $1.offset)
            }.map(\.element.title)
        }
        XCTAssertNotEqual(oldKeys([dinner, stayUp]), oldKeys([stayUp, dinner]))
        XCTAssertEqual([dinner, stayUp].sortedInCatalogOrder().map(\.title),
                       [stayUp, dinner].sortedInCatalogOrder().map(\.title))
    }

    /// 建立時間也相同（例如同一個時鐘刻度建的、或加入家庭時同一批匯入）再比 id。
    func testSameCreationTimeFallsBackToId() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let family = Family(name: "家", parentPIN: "0000")
        context.insert(family)
        let a = reward(family, "甲", cost: 15, createdAt: anchor, id: "00000000-0000-0000-0000-00000000000A")
        let b = reward(family, "乙", cost: 15, createdAt: anchor, id: "00000000-0000-0000-0000-00000000000B")
        XCTAssertEqual([b, a].sortedInCatalogOrder().map(\.title), ["甲", "乙"])
        XCTAssertEqual([a, b].sortedInCatalogOrder().map(\.title), ["甲", "乙"])
    }

    /// 家長拖曳排過的 sortOrder 仍然最優先，其次才是星數。
    func testManualSortOrderStillWins() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let family = Family(name: "家", parentPIN: "0000")
        context.insert(family)
        let cheapLast = reward(family, "便宜但排最後", cost: 5, sortOrder: 3, createdAt: anchor)
        let first = reward(family, "排第一", cost: 99, sortOrder: 1, createdAt: anchor.addingTimeInterval(5))
        let second = reward(family, "排第二", cost: 50, sortOrder: 2, createdAt: anchor.addingTimeInterval(9))
        XCTAssertEqual([cheapLast, second, first].sortedInCatalogOrder().map(\.title),
                       ["排第一", "排第二", "便宜但排最後"])
    }

    /// 預設獎勵的建立時間照目錄順序錯開：同一個基準、第 n 個往後 n 毫秒——由目錄序號決定，
    /// 不是各自在 `Reward.init` 讀時鐘。「選晚餐菜色」一定排在「晚睡 15 分鐘」前面，不靠時鐘解析度。
    ///
    /// 只比先後的話舊寫法（不指定 createdAt）也會過：記憶體資料庫照插入順序回傳，迴圈裡連續讀的
    /// `Date()` 本來就遞增。所以這裡比「和目錄序號對得上的間隔」：舊寫法的間隔是時鐘給的幾微秒，會失敗。
    func testSeededDefaultsFollowCatalogOrder() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        DataSeeder.seedInitialData(in: context, childNames: ["小明"])
        try context.save()
        let family = try XCTUnwrap(try context.fetch(FetchDescriptor<Family>()).first)
        let seeded = (family.rewards ?? []).filter { $0.builtinKey != nil }
        XCTAssertEqual(seeded.count, DataSeeder.defaultRewards.count)

        let byKey = Dictionary(uniqueKeysWithValues: seeded.map { ($0.builtinKey!, $0) })
        let createdInCatalogOrder = try DataSeeder.defaultRewards.map { try XCTUnwrap(byKey[$0.key]?.createdAt) }
        let base = try XCTUnwrap(createdInCatalogOrder.first)
        for (index, createdAt) in createdInCatalogOrder.enumerated() {
            XCTAssertEqual(createdAt.timeIntervalSince(base), Double(index) * 0.001, accuracy: 0.000_01,
                           "第 \(index) 個（\(DataSeeder.defaultRewards[index].key)）的建立時間要是基準＋\(index) 毫秒")
        }

        // 資料庫列順序不固定：不管拿到什麼順序，排出來都是目錄順序（兩個 15 星的照目錄先後）。
        for input in [seeded, Array(seeded.reversed())] {
            XCTAssertEqual(input.sortedInCatalogOrder().compactMap(\.builtinKey),
                           DataSeeder.defaultRewards.map(\.key))
        }
    }

    #if DEBUG
    /// 商店截圖的示範資料：三筆兌換每次都挑同樣的獎勵，核准的那筆固定是「晚睡 15 分鐘」
    /// （原本只照星數排，在兩個 15 星的獎勵之間跳）。
    ///
    /// 記憶體資料庫的 `family.rewards` 照插入順序回傳，只重種幾次抓不到「列順序不固定」（舊寫法也會過）；
    /// 正式的 SQLite 資料庫列順序不固定，所以把同一組獎勵用不同順序交給挑選的那一段
    /// （`DataSeeder.demoRedemptionRewards`），每種順序都要挑到同樣三個。
    func testDemoRedemptionsPickTheSameRewardsEveryTime() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        DataSeeder.seedScreenshotDemoData(in: context)
        try context.save()

        // 種出來的三筆（新到舊）：待審＝最便宜、核准＝晚睡 15 分鐘、拒絕＝買一本新書。
        let redemptions = try context.fetch(FetchDescriptor<RewardRedemption>())
        let keys = redemptions
            .sorted { $0.requestedAt > $1.requestedAt }
            .map { "\($0.status.rawValue):\($0.reward?.builtinKey ?? "-")" }
        XCTAssertEqual(keys, ["requested:tv_15min", "approved:stay_up_15min", "denied:new_book"])

        // 同一組獎勵換各種順序（原順序、倒序、每一種輪轉）交給挑選那一段，結果都一樣。
        let family = try XCTUnwrap(try context.fetch(FetchDescriptor<Family>()).first)
        let rewards = family.rewards ?? []
        XCTAssertEqual(rewards.count, DataSeeder.defaultRewards.count)
        var orders: [[Reward]] = [rewards, Array(rewards.reversed())]
        for shift in 1..<rewards.count {
            orders.append(Array(rewards[shift...] + rewards[..<shift]))
        }
        for (index, order) in orders.enumerated() {
            let picks = DataSeeder.demoRedemptionRewards(from: order)
            let got = [picks.pending, picks.approved, picks.denied].map { $0?.builtinKey ?? "-" }
            XCTAssertEqual(got, ["tv_15min", "stay_up_15min", "new_book"],
                           "輸入順序 \(index)：\(order.compactMap(\.builtinKey))")
        }
    }
    #endif
}
