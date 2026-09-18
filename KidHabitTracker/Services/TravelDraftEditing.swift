import Foundation

// MARK: - 旅行回憶：新增旅行草稿的移除操作（1.15.1）
//
// TravelTripFormSheet 的草稿是值型別（TravelImportResult／TravelDraftPlace／
// TravelDraftPhoto），移除照片或地點都是純函數：吃一份結果、回一份新結果，
// UI 拿回來直接指派，可獨立測試、不碰 SwiftData。
//
// 規則：地點的最後一張照片被移除時，該地點一併拿掉（草稿地點是從照片聚類
// 出來的，沒有照片就沒有存在的理由；真正存進去的 TravelPlace 不受此限）。

enum TravelDraftEditing {

    /// 移除一張草稿照片（地點內或「沒有位置」列都找）。找不到就原樣回傳。
    static func removePhoto(id: UUID, from result: TravelImportResult) -> TravelImportResult {
        var next = result
        if let placeIndex = next.places.firstIndex(where: { place in place.photos.contains { $0.id == id } }) {
            next.places[placeIndex].photos.removeAll { $0.id == id }
            if next.places[placeIndex].photos.isEmpty {
                next.places.remove(at: placeIndex)
            }
            return next
        }
        next.unlocated.removeAll { $0.id == id }
        return next
    }

    /// 移除一個草稿地點（連同它的照片）。找不到就原樣回傳。
    static func removePlace(id: UUID, from result: TravelImportResult) -> TravelImportResult {
        var next = result
        next.places.removeAll { $0.id == id }
        return next
    }

    /// 草稿裡的照片總數（地點內＋沒有位置）——「共 M 張」用。
    static func photoCount(of result: TravelImportResult) -> Int {
        result.places.reduce(0) { $0 + $1.photos.count } + result.unlocated.count
    }
}
