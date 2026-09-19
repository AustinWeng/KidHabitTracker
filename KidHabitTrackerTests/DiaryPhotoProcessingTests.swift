import XCTest
import SwiftData
import UIKit
@testable import KidHabitTracker

/// 1.13 日記批 — 照片處理：
/// * DiaryPhotoCompressor（編輯頁入庫壓縮，ImageIO downsample、以像素計）
/// * DiaryThumbnailCache（列表縮圖：背景 context 讀一次 → 200px 落 Caches，
///   之後只讀小檔；沒照片寫標記；prune 掃已刪日記）。
@MainActor
final class DiaryPhotoProcessingTests: XCTestCase {

    override func setUp() {
        super.setUp()
        DiaryThumbnailCache.removeAll()
    }

    override func tearDown() {
        DiaryThumbnailCache.removeAll()
        super.tearDown()
    }

    // MARK: - fixtures

    /// scale=1 的純色 JPEG（寬高即像素）。
    private func makeJPEG(width: Int, height: Int) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: width, height: height)
        let image = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor.orange.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            UIColor.blue.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: width / 2, height: height / 2))
        }
        return image.jpegData(compressionQuality: 0.9)!
    }

    /// UIImage(data:) 的 scale 固定 1 → size 即像素尺寸。
    private func pixelSize(of data: Data) throws -> CGSize {
        let image = try XCTUnwrap(UIImage(data: data))
        return CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
    }

    private func makeInMemoryContainer() throws -> ModelContainer {
        let schema = Schema([
            Family.self, UserProfile.self, TaskTemplate.self,
            TaskAssignment.self, TaskInstance.self, Reward.self,
            RewardRedemption.self, StreakRecord.self, Achievement.self,
            LevelDefinition.self, GrowthRecord.self, PenaltyRecord.self,
            DiaryEntry.self,
            TravelTrip.self, TravelPlace.self, TravelPhoto.self,
        ])
        let config = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        return try ModelContainer(for: schema, configurations: [config])
    }

    // MARK: - DiaryPhotoCompressor

    /// 4000×3000 → 長邊 1600 **px**（舊版 UIGraphicsImageRenderer 吃螢幕 scale，
    /// @3x 會做出 4800×3600）。
    func testCompressorDownsamplesLongestSideTo1600Pixels() throws {
        let raw = makeJPEG(width: 4000, height: 3000)
        let out = try XCTUnwrap(DiaryPhotoCompressor.compressedPhotoData(from: raw))
        let size = try pixelSize(of: out)
        XCTAssertEqual(size.width, 1600, accuracy: 1)
        XCTAssertEqual(size.height, 1200, accuracy: 1)
        XCTAssertEqual(out.prefix(2), Data([0xFF, 0xD8]), "應為 JPEG")
        XCTAssertLessThan(out.count, raw.count)

        // 直式：長邊仍是 1600
        let portrait = try XCTUnwrap(DiaryPhotoCompressor.compressedPhotoData(from: makeJPEG(width: 1500, height: 4000)))
        let portraitSize = try pixelSize(of: portrait)
        XCTAssertEqual(portraitSize.height, 1600, accuracy: 1)
        XCTAssertEqual(portraitSize.width, 600, accuracy: 1)
    }

    func testCompressorKeepsSmallImagesAtOriginalPixelSize() throws {
        let out = try XCTUnwrap(DiaryPhotoCompressor.compressedPhotoData(from: makeJPEG(width: 800, height: 600)))
        let size = try pixelSize(of: out)
        XCTAssertEqual(size.width, 800, accuracy: 1)
        XCTAssertEqual(size.height, 600, accuracy: 1)
    }

    func testCompressorRejectsNonImageData() {
        XCTAssertNil(DiaryPhotoCompressor.compressedPhotoData(from: Data(repeating: 0x5A, count: 1024)))
        XCTAssertNil(DiaryPhotoCompressor.compressedPhotoData(from: Data()))
    }

    func testCompressorBackgroundVariantProducesSameResult() async throws {
        let raw = makeJPEG(width: 3200, height: 2400)
        let compressed = await DiaryPhotoCompressor.compressInBackground(raw)
        let background = try XCTUnwrap(compressed)
        let size = try pixelSize(of: background)
        XCTAssertEqual(size.width, 1600, accuracy: 1)
        XCTAssertEqual(size.height, 1200, accuracy: 1)
        let garbage = await DiaryPhotoCompressor.compressInBackground(Data([1, 2, 3]))
        XCTAssertNil(garbage)
    }

    // MARK: - DiaryThumbnailCache

    func testMakeThumbnailDataRespectsMaxPixelSize() throws {
        let raw = makeJPEG(width: 1600, height: 1200)
        let thumb = try XCTUnwrap(DiaryThumbnailCache.makeThumbnailData(from: raw, maxPixelSize: 200))
        let size = try pixelSize(of: thumb)
        XCTAssertEqual(size.width, 200, accuracy: 1)
        XCTAssertEqual(size.height, 150, accuracy: 1)
        XCTAssertLessThan(thumb.count, raw.count / 4, "縮圖要遠小於原圖")
        XCTAssertNil(DiaryThumbnailCache.makeThumbnailData(from: Data([0, 1, 2]), maxPixelSize: 200))
    }

    func testThumbnailCacheGeneratesFromContainerThenServesFromDiskAndMemory() throws {
        let container = try makeInMemoryContainer()
        let context = ModelContext(container)
        let family = Family(name: "測試家庭", parentPIN: "0000")
        context.insert(family)
        let child = UserProfile(family: family, name: "阿倢", role: .child, avatarName: "face.smiling")
        context.insert(child)
        let withPhoto = DiaryEntry(child: child, text: "有照片")
        withPhoto.photos = [makeJPEG(width: 1600, height: 1200)]
        context.insert(withPhoto)
        let noPhoto = DiaryEntry(child: child, text: "沒照片")
        context.insert(noPhoto)
        try context.save()

        let key = DiaryThumbnailCache.key(id: withPhoto.id, updatedAt: withPhoto.updatedAt)
        let keyNone = DiaryThumbnailCache.key(id: noPhoto.id, updatedAt: noPhoto.updatedAt)
        XCTAssertTrue(DiaryThumbnailCache.cachedOnDisk(key) == nil, "尚未產生：磁碟沒有紀錄")
        XCTAssertFalse(DiaryThumbnailCache.isKnownInMemory(key))

        // 產生：從背景 container 讀 photo1Data → ≤200px
        let image = try XCTUnwrap(DiaryThumbnailCache.generate(entryID: withPhoto.id, key: key, container: container))
        XCTAssertLessThanOrEqual(max(image.size.width * image.scale, image.size.height * image.scale), 200)
        XCTAssertTrue(DiaryThumbnailCache.isKnownInMemory(key))
        XCTAssertNotNil(DiaryThumbnailCache.cachedInMemory(key))

        // 磁碟命中（清掉記憶體後仍拿得到）
        let disk = DiaryThumbnailCache.cachedOnDisk(key)
        XCTAssertTrue(disk != nil)
        XCTAssertNotNil(disk ?? nil)

        // 沒照片：generate 回 nil，但磁碟記了「沒照片」標記、記憶體也知道
        XCTAssertNil(DiaryThumbnailCache.generate(entryID: noPhoto.id, key: keyNone, container: container))
        let diskNone = DiaryThumbnailCache.cachedOnDisk(keyNone)
        XCTAssertTrue(diskNone != nil, "沒照片也要有紀錄，下次不必再開 blob")
        XCTAssertNil(diskNone ?? nil)
        XCTAssertTrue(DiaryThumbnailCache.isKnownInMemory(keyNone))
        XCTAssertNil(DiaryThumbnailCache.cachedInMemory(keyNone))

        // 不存在的日記 → nil 且視同沒照片
        let ghostKey = DiaryThumbnailCache.key(id: UUID(), updatedAt: Date())
        XCTAssertNil(DiaryThumbnailCache.generate(entryID: UUID(), key: ghostKey, container: container))

        // prune：只留 key，其餘（keyNone、ghostKey）掃掉
        let files = try FileManager.default.contentsOfDirectory(atPath: DiaryThumbnailCache.directory.path)
        XCTAssertEqual(files.count, 3)
        XCTAssertEqual(DiaryThumbnailCache.prune(keepingKeys: [key]), 2)
        let remaining = try FileManager.default.contentsOfDirectory(atPath: DiaryThumbnailCache.directory.path)
        XCTAssertEqual(remaining.count, 1)
        XCTAssertTrue(remaining[0].hasPrefix(key))
        XCTAssertTrue(DiaryThumbnailCache.cachedOnDisk(keyNone) == nil)
    }

    func testThumbnailKeyChangesWhenEntryUpdated() {
        let id = UUID()
        let a = DiaryThumbnailCache.key(id: id, updatedAt: Date(timeIntervalSince1970: 1_000))
        let b = DiaryThumbnailCache.key(id: id, updatedAt: Date(timeIntervalSince1970: 2_000))
        XCTAssertNotEqual(a, b)
        XCTAssertTrue(a.hasPrefix(id.uuidString))
    }
}
