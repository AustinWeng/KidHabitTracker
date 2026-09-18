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
// * Travel 三個 entity **仍在容器 model**（16 個 model 的聯集）裡，只是不屬於
//   主 store 的 configuration。1.15 主 store 殘留的 ZTRAVELTRIP／ZTRAVELPLACE／
//   ZTRAVELPHOTO 會被 Core Data **就地輕量遷移**（TravelTrip 拿掉 ZFAMILY 關係欄、
//   加 ZFAMILYID；Family 拿掉 trips、加 4 個共享欄）並**保留舊列**——舊列對
//   SwiftData 不可見（FetchDescriptor 只路由到 Travel store），externalStorage
//   blob 也一起留在主 store（TravelStoreSplitTests 用 1.15 build 產生的真實
//   store fixture 驗證）。版圖本身不搬不刪；App 啟動時 LegacyTravelMigration
//   把這些列讀進 Travel store、再刪掉主 store 舊列（設計與 crash-safe 順序見該檔）。
// * 單元測試只以 cloudKitDatabase .none 開舊 store；.automatic 只在模擬器以
//   -forceCloudKitOnSimulator（無 iCloud 帳號）驗過容器初始化＋就地遷移正常。
//   鏡射匯入遇到私有庫既有 CD_TravelTrip／Place／Photo 紀錄會不會反覆出錯，
//   要 1.15→1.16 升級實機腳本（TRAVEL_SHARE_1.16_SPEC 五）才有證據。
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

    /// App 工廠最後一道 fallback：Travel.store 檔開不起來（損毀／磁碟權限）時改用
    /// 記憶體模式，讓家庭資料照常開、旅行資料本次啟動看不到也不保存（設定頁
    /// 診斷卡會顯示原因）。不自動刪檔重建——那是使用者資料。
    static func travelInMemoryConfiguration() -> ModelConfiguration {
        ModelConfiguration(travelStoreName, schema: travelSchema(), isStoredInMemoryOnly: true, cloudKitDatabase: .none)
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
    /// 孤兒照片一併 delete。不 save——盡量與呼叫端的家庭刪除放在同一次 save；
    /// 但 Core Data 對多個 persistent store 是逐 store commit、**跨 store 不保證
    /// 原子**：極端情況（主 store 已落盤、Travel store 寫入失敗）會留下「家庭沒了、
    /// 旅行還在」，之後 onboarding 重建家庭時舊旅行會以 familyId 指向不存在家庭
    /// 的形式重新出現在旅行頁。機率極低、1.15 的單 store cascade 沒有這個窗口——
    /// 目前接受並記錄（呼叫端 catch 只回報不重試）。主 context 從頭到尾不碰 imageData。
    ///
    /// 只清 Travel store：從 1.15 升級的裝置在主 store 殘留的舊旅行列（含照片
    /// blob）對 SwiftData 不可見、這裡刪不到——它們由 App 首次啟動的
    /// LegacyTravelMigration 搬進 Travel store 後就地刪除（同一個函式也在暫時容器
    /// 的 context 上跑，所以這裡不能假設 context 只路由到 Travel store）。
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
