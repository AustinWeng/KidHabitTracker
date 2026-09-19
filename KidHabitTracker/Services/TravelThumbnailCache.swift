import Foundation
import SwiftData
import UIKit

// MARK: - 旅行回憶：照片縮圖快取（1.15）

/// TravelPhoto 的列表／地圖縮圖快取，結構照抄 `DiaryThumbnailCache`（1.13）：
///   1. 第一次看到某張照片 → 背景用 `loader` 從**臨時 ModelContext** 讀 imageData、
///      ImageIO 縮成 ≤200px JPEG 存進 Caches/TravelThumbnails/，主 context 的
///      model 物件永遠不碰 externalStorage blob；
///   2. 之後只讀小檔（≈10 KB）＋記憶體 NSCache；
///   3. 讀不到（照片已刪／沒 imageData）也寫一個標記檔，下次不用再開 blob。
/// 快取 key 帶 updatedAt＋imageFetchedAt：照片改過就重做；1.16 家庭共享先建 metadata、
/// asset 稍後才下載（刻意不 bump updatedAt），下載完成 imageFetchedAt 有值 → key 換新
/// → UI 的 .task(id:) 重跑；metadata-only 時期不寫「讀不到」標記。`prune` 掃掉已刪
/// 照片與舊 key 的檔案。
/// Caches 目錄系統空間吃緊時可能被清——重新產生即可，不是資料正本。
///
/// 為什麼 `generate` 吃 loader 而不是直接 fetch TravelPhoto：服務層不依賴
/// @Model（模型與服務平行開發），UI 層接上時傳
/// `TravelThumbnailCache.generate(photoID:key:container:loader:)` 的 loader＝
/// 「臨時 ModelContext(container) fetch 單筆 TravelPhoto → imageData」即可。
enum TravelThumbnailCache {

    /// 從 container 讀出一張照片的原始 bytes；找不到回 nil。
    /// 呼叫端負責自己開臨時 ModelContext（不要用主 context）。
    typealias PhotoDataLoader = @Sendable (_ photoID: UUID, _ container: ModelContainer) -> Data?

    /// 縮圖最長邊（px）。卡片／地圖圖釘 ≤ 66pt @3x ≈ 198px，200 剛好。
    static let maxPixelSize = 200
    private static let noPhotoExtension = "nophoto"
    private static let imageExtension = "jpg"

    /// 記憶體層：UIImage 或 NSNull（＝這張讀不到）。NSCache 本身執行緒安全。
    /// countLimit 300：200px 縮圖解碼後 ≈160 KB/張，封頂 ≈48 MB，不等系統記憶體警告。
    nonisolated(unsafe) private static let memory: NSCache<NSString, AnyObject> = {
        let cache = NSCache<NSString, AnyObject>()
        cache.countLimit = 300
        return cache
    }()

    static var directory: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return caches.appendingPathComponent("TravelThumbnails", isDirectory: true)
    }

    static func key(id: UUID, updatedAt: Date, imageFetchedAt: Date?) -> String {
        let base = "\(id.uuidString)-\(Int(updatedAt.timeIntervalSince1970))"
        guard let imageFetchedAt else { return base }
        return "\(base)-f\(Int(imageFetchedAt.timeIntervalSince1970))"
    }

    /// 記憶體快取命中的縮圖；nil = 沒查過**或**這張讀不到（兩者對 UI 都是不顯示）。
    static func cachedInMemory(_ key: String) -> UIImage? {
        memory.object(forKey: key as NSString) as? UIImage
    }

    /// 記憶體是否已記錄這個 key（含「讀不到」）。
    static func isKnownInMemory(_ key: String) -> Bool {
        memory.object(forKey: key as NSString) != nil
    }

    /// 磁碟快取：小檔或「讀不到」標記。命中就順手放進記憶體層。
    /// 回傳 nil = 磁碟沒有紀錄（要去產生）；`.some(nil)` = 記錄為讀不到。
    static func cachedOnDisk(_ key: String) -> UIImage?? {
        let imageURL = directory.appendingPathComponent(key).appendingPathExtension(imageExtension)
        if let data = try? Data(contentsOf: imageURL), let image = UIImage(data: data) {
            memory.setObject(image, forKey: key as NSString)
            return .some(image)
        }
        let markerURL = directory.appendingPathComponent(key).appendingPathExtension(noPhotoExtension)
        if FileManager.default.fileExists(atPath: markerURL.path) {
            memory.setObject(NSNull(), forKey: key as NSString)
            return .some(nil)
        }
        return nil
    }

    /// 背景產生：`loader` 讀原始 bytes → 縮圖 → 落快取。
    /// 回傳縮圖（讀不到回 nil，`markMissing` 為 true 才寫「讀不到」標記——照片還在等
    /// 家庭共享下載 asset 時傳 false，下次進畫面會再試）。從 Task.detached 呼叫。
    static func generate(
        photoID: UUID, key: String, container: ModelContainer, loader: PhotoDataLoader, markMissing: Bool = true
    ) -> UIImage? {
        let photoData = loader(photoID, container)
        let thumbnailData = photoData.flatMap { makeThumbnailData(from: $0, maxPixelSize: maxPixelSize) }
        let image = thumbnailData.flatMap { UIImage(data: $0) }
        if image == nil, !markMissing {
            return nil
        }
        store(thumbnailData: image == nil ? nil : thumbnailData, image: image, key: key)
        return image
    }

    /// ImageIO 縮圖（不先解整張大圖；套 EXIF 方向）。與日記共用同一支實作。
    static func makeThumbnailData(from data: Data, maxPixelSize: Int) -> Data? {
        DiaryThumbnailCache.makeThumbnailData(from: data, maxPixelSize: maxPixelSize)
    }

    private static func store(thumbnailData: Data?, image: UIImage?, key: String) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let thumbnailData, let image {
            memory.setObject(image, forKey: key as NSString)
            try? thumbnailData.write(
                to: directory.appendingPathComponent(key).appendingPathExtension(imageExtension),
                options: .atomic
            )
        } else {
            memory.setObject(NSNull(), forKey: key as NSString)
            FileManager.default.createFile(
                atPath: directory.appendingPathComponent(key).appendingPathExtension(noPhotoExtension).path,
                contents: nil
            )
        }
    }

    /// 掃掉不在 `keepingKeys` 裡的快取檔（照片已刪／已改）。回傳刪掉的檔數。
    @discardableResult
    static func prune(keepingKeys: Set<String>) -> Int {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else {
            return 0
        }
        var removed = 0
        for name in names {
            let key = (name as NSString).deletingPathExtension
            guard !keepingKeys.contains(key) else { continue }
            if (try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))) != nil {
                removed += 1
            }
        }
        return removed
    }

    /// 移除單一 key（記憶體＋磁碟的縮圖檔與「讀不到」標記）：照片被移除時
    /// 立刻清，不等下次 prune。
    static func remove(key: String) {
        memory.removeObject(forKey: key as NSString)
        let base = directory.appendingPathComponent(key)
        try? FileManager.default.removeItem(at: base.appendingPathExtension(imageExtension))
        try? FileManager.default.removeItem(at: base.appendingPathExtension(noPhotoExtension))
    }

    /// 清空整個快取（記憶體＋磁碟）：測試、「刪除所有資料」、遠端刪除 wipe 用。
    static func removeAll() {
        memory.removeAllObjects()
        try? FileManager.default.removeItem(at: directory)
    }

    /// 測試用：只清記憶體層（模擬系統回收 NSCache），驗磁碟層回填。
    static func removeAllInMemoryForTesting() {
        memory.removeAllObjects()
    }
}

// MARK: - 「刪除所有資料」／遠端刪除 wipe：本機快取一併清

/// Caches 裡會洩漏內容的東西：日記照片縮圖、旅行照片縮圖（≤200px）、
/// 畫著家庭去過地點的入口卡地圖快照。資料刪掉後這些也不該留在裝置上。
enum TravelLocalCaches {
    static func removeAll() {
        Task.detached(priority: .utility) {
            DiaryThumbnailCache.removeAll()
            TravelThumbnailCache.removeAll()
            try? FileManager.default.removeItem(at: TravelMapSnapshotRenderer.directory)
        }
    }
}
