import Foundation
import SwiftData

/// 時間軸旅程卡的封面解析（1.16.0 (1) TestFlight 閃退修正）。
///
/// 口徑：coverPhotoId 指到的照片優先；沒設（示範資料、舊版搬遷來的旅行）或對不到
/// （照片被刪、另一位家長的照片還沒同步到）→ 退回這趟「第一個地點的第一張」
/// （地點依 visitedAt／sortOrder、照片依 sortOrder／takenAt——與 TravelTripSaver
/// 自動補封面、TravelPhotoRemoval 重算封面同一份排序）；沒有任何照片 → nil。
///
/// 為什麼不用 `#Predicate { $0.place?.trip?.id == tripID }`：SwiftData 把兩層
/// optional chaining 轉成 `TERNARY(place != nil, place.trip, nil).id`，Core Data 在
/// SQLite store 產 SQL 時丟 NSInvalidArgumentException「Unsupported function
/// expression」——Objective-C 例外，`try?` 攔不住，App 直接 abort。
/// **鐵則：#Predicate／SortDescriptor 不跨 optional 關聯再取屬性**（單層 `$0.id`、
/// `$0.trip == nil` 這類可以）；要跨關聯就在記憶體內走關係陣列。
///
/// 主 context 只讀照片的 id／sortOrder／takenAt／updatedAt／imageFetchedAt，
/// 不碰 imageData（externalStorage，不會因為 fault 列就讀進 bytes）。
@MainActor
enum TravelCoverResolver {

    /// 縮圖需要的三個欄位（id＋updatedAt＋imageFetchedAt 組 TravelThumbnailCache key）。
    struct Cover: Equatable {
        let id: UUID
        let updatedAt: Date
        let imageFetchedAt: Date?

        init(id: UUID, updatedAt: Date, imageFetchedAt: Date?) {
            self.id = id
            self.updatedAt = updatedAt
            self.imageFetchedAt = imageFetchedAt
        }

        init(_ photo: TravelPhoto) {
            self.init(id: photo.id, updatedAt: photo.updatedAt, imageFetchedAt: photo.imageFetchedAt)
        }
    }

    static func resolve(for trip: TravelTrip, in modelContext: ModelContext) -> Cover? {
        if let coverID = trip.coverPhotoId {
            // 單層 `$0.id == coverID`：可轉譯成 SQL，fetchLimit 1 不 fault 整批。
            var byID = FetchDescriptor<TravelPhoto>(predicate: #Predicate { $0.id == coverID })
            byID.fetchLimit = 1
            if let photo = try? modelContext.fetch(byID).first {
                return Cover(photo)
            }
        }
        return TravelPhotoRemoval.firstPhoto(in: trip).map(Cover.init)
    }
}
