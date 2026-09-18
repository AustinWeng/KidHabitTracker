import Foundation
import CoreLocation
import SwiftData

/// 1.15 旅行回憶：地點底下的一張照片（壓縮後 JPEG＋EXIF 讀出的拍攝時間與座標）。
/// 同步鐵則見 TravelTrip.swift 檔頭：照片只存本機＋私有 iCloud 鏡像
/// （externalStorage → CloudKit 鏡射時自動轉 CKAsset），絕不進家庭公有快照。
///
/// CloudKit 鐵則：全欄位 optional 或帶 default、關係 optional。
@Model
final class TravelPhoto {
    var id: UUID = UUID()
    var place: TravelPlace?
    /// 壓縮後的 JPEG（DiaryPhotoCompressor 口徑：長邊 1600px、品質 0.7）。
    /// 壓縮會把 EXIF 一併剝掉，所以拍攝時間／座標要在入庫前先讀出來存下面的欄位。
    @Attribute(.externalStorage) var imageData: Data? = nil
    /// EXIF DateTimeOriginal（拍攝當地牆鐘時間，見 TravelPhotoMetadata）；nil = 沒有 EXIF。
    var takenAt: Date?
    /// EXIF GPS；nil = 照片沒帶座標。
    var latitude: Double?
    var longitude: Double?
    var sortOrder: Int = 0
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
    /// 1.16 PR2：imageData 落地的時間。nil＝還沒有照片 bytes——家庭共享 pull 先建
    /// metadata、asset 稍後分批下載，這個欄位讓引擎與縮圖判斷「還沒下載」而不用
    /// 讀 imageData。本機新增（有 imageData）時＝建立時間；下載完成時＝當時。
    /// **不是** LWW 時鐘：下載完成不 bump updatedAt。optional 以利輕量遷移。
    var imageFetchedAt: Date?

    var coordinate: CLLocationCoordinate2D? {
        guard let latitude, let longitude else { return nil }
        return CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    init(
        place: TravelPlace?,
        imageData: Data? = nil,
        takenAt: Date? = nil,
        latitude: Double? = nil,
        longitude: Double? = nil,
        sortOrder: Int = 0
    ) {
        self.id = UUID()
        self.place = place
        self.imageData = imageData
        self.takenAt = takenAt
        self.latitude = latitude
        self.longitude = longitude
        self.sortOrder = sortOrder
        self.createdAt = Date()
        self.updatedAt = Date()
        self.imageFetchedAt = imageData == nil ? nil : Date()
    }
}
