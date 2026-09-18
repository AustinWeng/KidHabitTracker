import XCTest
import SwiftData
import UIKit
@testable import KidHabitTracker

/// 1.15 旅行回憶 — 縮圖快取（TravelThumbnailCache，loader 版）：
/// 比照 DiaryPhotoProcessingTests：產生 → 記憶體 → 磁碟 → 「讀不到」標記 → prune。
/// 服務層不依賴 TravelPhoto @Model，`generate` 的 loader 由測試用字典假裝資料庫。
@MainActor
final class TravelThumbnailCacheTests: XCTestCase {

    override func setUp() {
        super.setUp()
        TravelThumbnailCache.removeAll()
    }

    override func tearDown() {
        TravelThumbnailCache.removeAll()
        super.tearDown()
    }

    // MARK: - fixtures

    /// scale=1 的純色 JPEG（寬高即像素）。
    private func makeJPEG(width: Int, height: Int) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: width, height: height)
        let image = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor.systemGreen.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            UIColor.systemPink.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: width / 2, height: height / 2))
        }
        return image.jpegData(compressionQuality: 0.9)!
    }

    private func pixelSize(of image: UIImage) -> CGSize {
        CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
    }

    /// 現有 13 個 model 的 in-memory 容器（TravelPhoto 模型由另一條線開發，
    /// 這裡只需要一個真 ModelContainer 傳給 loader）。
    private func makeInMemoryContainer() throws -> ModelContainer {
        let schema = Schema([
            Family.self, UserProfile.self, TaskTemplate.self,
            TaskAssignment.self, TaskInstance.self, Reward.self,
            RewardRedemption.self, StreakRecord.self, Achievement.self,
            LevelDefinition.self, GrowthRecord.self, PenaltyRecord.self,
            DiaryEntry.self,
        ])
        let config = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        return try ModelContainer(for: schema, configurations: [config])
    }

    // MARK: - tests

    func testMakeThumbnailDataRespectsMaxPixelSize() throws {
        let raw = makeJPEG(width: 1600, height: 1200)
        let thumb = try XCTUnwrap(TravelThumbnailCache.makeThumbnailData(from: raw, maxPixelSize: 200))
        let image = try XCTUnwrap(UIImage(data: thumb))
        let size = pixelSize(of: image)
        XCTAssertEqual(size.width, 200, accuracy: 1)
        XCTAssertEqual(size.height, 150, accuracy: 1)
        XCTAssertLessThan(thumb.count, raw.count / 4, "縮圖要遠小於原圖")
        XCTAssertNil(TravelThumbnailCache.makeThumbnailData(from: Data([0, 1, 2]), maxPixelSize: 200))
    }

    func testGenerateViaLoaderThenServesFromMemoryAndDisk() throws {
        let container = try makeInMemoryContainer()
        let withPhoto = UUID()
        let noPhoto = UUID()
        let store: [UUID: Data] = [withPhoto: makeJPEG(width: 1600, height: 1200)]
        let loader: TravelThumbnailCache.PhotoDataLoader = { id, _ in store[id] }

        let now = Date()
        let key = TravelThumbnailCache.key(id: withPhoto, updatedAt: now, imageFetchedAt: now)
        let keyNone = TravelThumbnailCache.key(id: noPhoto, updatedAt: now, imageFetchedAt: now)
        XCTAssertTrue(TravelThumbnailCache.cachedOnDisk(key) == nil, "尚未產生：磁碟沒有紀錄")
        XCTAssertFalse(TravelThumbnailCache.isKnownInMemory(key))
        XCTAssertNil(TravelThumbnailCache.cachedInMemory(key))

        // 產生：loader 讀 bytes → ≤200px
        let image = try XCTUnwrap(TravelThumbnailCache.generate(photoID: withPhoto, key: key, container: container, loader: loader))
        let size = pixelSize(of: image)
        XCTAssertLessThanOrEqual(max(size.width, size.height), 200)
        XCTAssertEqual(size.width, 200, accuracy: 1)
        XCTAssertTrue(TravelThumbnailCache.isKnownInMemory(key))
        XCTAssertNotNil(TravelThumbnailCache.cachedInMemory(key))

        // 磁碟命中（小檔存在、可讀回）
        let fileURL = TravelThumbnailCache.directory.appendingPathComponent(key).appendingPathExtension("jpg")
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
        let disk = TravelThumbnailCache.cachedOnDisk(key)
        XCTAssertTrue(disk != nil)
        XCTAssertNotNil(disk ?? nil)

        // 讀不到：generate 回 nil，但磁碟記了標記、記憶體也知道
        XCTAssertNil(TravelThumbnailCache.generate(photoID: noPhoto, key: keyNone, container: container, loader: loader))
        let diskNone = TravelThumbnailCache.cachedOnDisk(keyNone)
        XCTAssertTrue(diskNone != nil, "讀不到也要有紀錄，下次不必再開 blob")
        XCTAssertNil(diskNone ?? nil)
        XCTAssertTrue(TravelThumbnailCache.isKnownInMemory(keyNone))
        XCTAssertNil(TravelThumbnailCache.cachedInMemory(keyNone))

        // loader 回的不是圖 → 視同讀不到
        let garbageID = UUID()
        let garbageKey = TravelThumbnailCache.key(id: garbageID, updatedAt: now, imageFetchedAt: now)
        XCTAssertNil(TravelThumbnailCache.generate(photoID: garbageID, key: garbageKey, container: container) { _, _ in Data([9, 9, 9]) })

        // prune：只留 key，其餘（keyNone、garbageKey）掃掉
        let files = try FileManager.default.contentsOfDirectory(atPath: TravelThumbnailCache.directory.path)
        XCTAssertEqual(files.count, 3)
        XCTAssertEqual(TravelThumbnailCache.prune(keepingKeys: [key]), 2)
        let remaining = try FileManager.default.contentsOfDirectory(atPath: TravelThumbnailCache.directory.path)
        XCTAssertEqual(remaining.count, 1)
        XCTAssertTrue(remaining[0].hasPrefix(key))
        XCTAssertTrue(TravelThumbnailCache.cachedOnDisk(keyNone) == nil)
    }

    func testLoaderReceivesPhotoIDAndContainer() throws {
        let container = try makeInMemoryContainer()
        let photoID = UUID()
        let key = TravelThumbnailCache.key(id: photoID, updatedAt: Date(), imageFetchedAt: Date())
        let expected = makeJPEG(width: 300, height: 200)
        let expectedContainer = container
        /// @Sendable loader 不能直接改捕捉的 var，用鎖保護的盒子記錄。
        final class Recorder: @unchecked Sendable {
            private let lock = NSLock()
            private var _seen: (UUID, ModelContainer)?
            var seen: (UUID, ModelContainer)? {
                get { lock.withLock { _seen } }
                set { lock.withLock { _seen = newValue } }
            }
        }
        let recorder = Recorder()
        let image = TravelThumbnailCache.generate(photoID: photoID, key: key, container: container) { id, c in
            recorder.seen = (id, c)
            return expected
        }
        XCTAssertNotNil(image)
        XCTAssertEqual(recorder.seen?.0, photoID)
        XCTAssertTrue(recorder.seen?.1 === expectedContainer, "loader 拿到的是同一個 container")
    }

    func testDiskCacheSurvivesMemoryReset() throws {
        let container = try makeInMemoryContainer()
        let photoID = UUID()
        let key = TravelThumbnailCache.key(id: photoID, updatedAt: Date(), imageFetchedAt: Date())
        let bytes = makeJPEG(width: 800, height: 600)
        XCTAssertNotNil(TravelThumbnailCache.generate(photoID: photoID, key: key, container: container) { _, _ in bytes })

        // 只清記憶體層（模擬系統回收 NSCache），磁碟仍在
        TravelThumbnailCache.removeAllInMemoryForTesting()
        XCTAssertFalse(TravelThumbnailCache.isKnownInMemory(key))
        let disk = TravelThumbnailCache.cachedOnDisk(key)
        XCTAssertNotNil(disk ?? nil)
        XCTAssertTrue(TravelThumbnailCache.isKnownInMemory(key), "磁碟命中順手回填記憶體")
    }

    func testThumbnailKeyChangesWhenPhotoUpdated() {
        let id = UUID()
        let a = TravelThumbnailCache.key(id: id, updatedAt: Date(timeIntervalSince1970: 1_000), imageFetchedAt: nil)
        let b = TravelThumbnailCache.key(id: id, updatedAt: Date(timeIntervalSince1970: 2_000), imageFetchedAt: nil)
        XCTAssertNotEqual(a, b)
        XCTAssertTrue(a.hasPrefix(id.uuidString))
        XCTAssertNotEqual(TravelThumbnailCache.directory, DiaryThumbnailCache.directory, "與日記快取分目錄")
    }

    // MARK: - 1.16 家庭共享：asset 稍後才到

    /// 下載完成不 bump updatedAt（LWW 時鐘），但 imageFetchedAt 有值 → key 換新，
    /// 舊 key 上 metadata-only 時期的紀錄不會擋住新縮圖。
    func testKeyChangesWhenImageFetchedAtArrives() {
        let id = UUID()
        let updatedAt = Date(timeIntervalSince1970: 1_000)
        let before = TravelThumbnailCache.key(id: id, updatedAt: updatedAt, imageFetchedAt: nil)
        let after = TravelThumbnailCache.key(id: id, updatedAt: updatedAt, imageFetchedAt: Date(timeIntervalSince1970: 5_000))
        XCTAssertNotEqual(before, after)
        XCTAssertTrue(after.hasPrefix(before), "同一張照片的 key 前綴一致（prune 靠完整 key 比對）")
    }

    /// metadata-only（imageData 還沒到）：generate(markMissing: false) 不寫「讀不到」標記、
    /// 記憶體也不放 NSNull；bytes 到了之後同一個 key 再產生就有圖。
    func testMetadataOnlyPhotoDoesNotLeaveStaleNoPhotoMarker() throws {
        let container = try makeInMemoryContainer()
        let photoID = UUID()
        let key = TravelThumbnailCache.key(id: photoID, updatedAt: Date(), imageFetchedAt: nil)

        XCTAssertNil(TravelThumbnailCache.generate(photoID: photoID, key: key, container: container, loader: { _, _ in nil }, markMissing: false))
        XCTAssertFalse(TravelThumbnailCache.isKnownInMemory(key), "還沒下載：記憶體不記「讀不到」")
        XCTAssertTrue(TravelThumbnailCache.cachedOnDisk(key) == nil, "還沒下載：磁碟不寫標記")

        // 對照：markMissing（預設）會寫標記
        XCTAssertNil(TravelThumbnailCache.generate(photoID: photoID, key: key + "-x", container: container, loader: { _, _ in nil }))
        XCTAssertTrue(TravelThumbnailCache.isKnownInMemory(key + "-x"))

        let bytes = makeJPEG(width: 400, height: 300)
        XCTAssertNotNil(TravelThumbnailCache.generate(photoID: photoID, key: key, container: container, loader: { _, _ in bytes }, markMissing: true))
        XCTAssertNotNil(TravelThumbnailCache.cachedInMemory(key))
        XCTAssertNotNil(TravelThumbnailCache.cachedOnDisk(key) ?? nil)
    }
}
