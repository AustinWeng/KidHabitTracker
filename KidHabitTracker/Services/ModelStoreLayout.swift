import Foundation
import SwiftData

// MARK: - 兩個 SwiftData store 的版圖（1.16 PR1）
//
// ┌─ ModelContainer（schema = 全部 16 個 model）──────────────────────────┐
// │  primary  "KidHabitTracker"  13 個 model   cloudKitDatabase .automatic  │
// │           Family／UserProfile／Task…／Diary（家庭資料，私有庫鏡射）      │
// │  travel   "Travel"            3 個 model   cloudKitDatabase .none       │
// │           TravelTrip／TravelPlace／TravelPhoto（1.16 走 CKShare 共享區域）│
// └──────────────────────────────────────────────────────────────────────┘
//
// 規則：
// * 兩個 configuration 的 schema 互斥、聯集＝容器 schema（Apple 文件的
//   multi-store 寫法）；跨 store 不能有關係，所以 TravelTrip 用 familyId
//   而不是 `family` 關係。
// * App、Preview、測試都從這裡拿 model 清單與 schema，避免三處各抄一份
//   之後漏掉新 model。
// * 1.15 主 store 殘留的 Travel 資料表由 Core Data 輕量遷移（移除 entity）
//   處理；PR1 不搬遷資料（只有 TestFlight 有旅行資料）。
enum ModelStoreLayout {

    /// 主 store 的檔名（Application Support/KidHabitTracker.store）。
    static let primaryStoreName = "KidHabitTracker"
    /// 旅行 store 的檔名（Application Support/Travel.store）。
    static let travelStoreName = "Travel"

    /// 家庭資料 13 個 model（私有庫鏡射）。
    static var primaryModelTypes: [any PersistentModel.Type] {
        [
            Family.self,
            UserProfile.self,
            TaskTemplate.self,
            TaskAssignment.self,
            TaskInstance.self,
            Reward.self,
            RewardRedemption.self,
            StreakRecord.self,
            Achievement.self,
            LevelDefinition.self,
            GrowthRecord.self,
            PenaltyRecord.self,
            DiaryEntry.self,
        ]
    }

    /// 旅行回憶 3 個 model（獨立 store，不鏡射）。
    static var travelModelTypes: [any PersistentModel.Type] {
        [TravelTrip.self, TravelPlace.self, TravelPhoto.self]
    }

    /// 全部 16 個 model（容器 schema）。
    static var allModelTypes: [any PersistentModel.Type] {
        primaryModelTypes + travelModelTypes
    }

    static func primarySchema() -> Schema { Schema(primaryModelTypes) }
    static func travelSchema() -> Schema { Schema(travelModelTypes) }
    static func fullSchema() -> Schema { Schema(allModelTypes) }

    /// 主 store 的 configuration（正式路徑：Application Support/KidHabitTracker.store）。
    static func primaryConfiguration(cloudKitDatabase: ModelConfiguration.CloudKitDatabase) -> ModelConfiguration {
        ModelConfiguration(primaryStoreName, schema: primarySchema(), cloudKitDatabase: cloudKitDatabase)
    }

    /// 旅行 store 的 configuration（正式路徑：Application Support/Travel.store）。
    /// 永遠 `.none`：旅行資料 1.16 起只走 CKShare 共享區域，不進私有庫鏡射。
    static func travelConfiguration() -> ModelConfiguration {
        ModelConfiguration(travelStoreName, schema: travelSchema(), cloudKitDatabase: .none)
    }

    /// 測試／診斷用：指定檔案路徑的兩個 configuration（同名規則，cloudKit 一律 .none）。
    static func primaryConfiguration(url: URL) -> ModelConfiguration {
        ModelConfiguration(primaryStoreName, schema: primarySchema(), url: url, cloudKitDatabase: .none)
    }

    static func travelConfiguration(url: URL) -> ModelConfiguration {
        ModelConfiguration(travelStoreName, schema: travelSchema(), url: url, cloudKitDatabase: .none)
    }

    /// 開容器：容器 schema 是 16 個 model 的聯集，兩個 configuration 各管自己的子集。
    static func makeContainer(primary: ModelConfiguration, travel: ModelConfiguration) throws -> ModelContainer {
        try ModelContainer(for: fullSchema(), configurations: [primary, travel])
    }
}

// MARK: - 旅行資料的整批刪除

/// 刪家庭／清本機資料的路徑用：Family 不再 cascade 到旅行（不同 store），
/// 這裡把 Travel store 裡的旅行、地點、照片全部標記刪除（呼叫端負責 save）。
enum TravelStore {

    /// 把 `context` 裡所有 TravelTrip（cascade 到地點→照片）以及任何孤兒地點／
    /// 孤兒照片一併 delete。不 save——與呼叫端的家庭刪除放在同一次 save，
    /// 要嘛一起成功、要嘛 rollback 一起復原。主 context 從頭到尾不碰 imageData。
    static func deleteAllTravelData(in context: ModelContext) throws {
        for trip in try context.fetch(FetchDescriptor<TravelTrip>()) {
            context.delete(trip)
        }
        // cascade 只在 save 時展開；這裡順手把沒有旅行的地點、沒有地點的照片
        // （舊 bug 或半途失敗留下的孤兒）也清掉，讓 Travel store 真正歸零。
        let orphanPlaces = FetchDescriptor<TravelPlace>(predicate: #Predicate { $0.trip == nil })
        for place in try context.fetch(orphanPlaces) {
            context.delete(place)
        }
        let orphanPhotos = FetchDescriptor<TravelPhoto>(predicate: #Predicate { $0.place == nil })
        for photo in try context.fetch(orphanPhotos) {
            context.delete(photo)
        }
    }
}
