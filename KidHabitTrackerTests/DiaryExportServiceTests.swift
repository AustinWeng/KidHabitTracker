import XCTest
import SwiftData
@testable import KidHabitTracker

/// 1.11 匯出批 — DiaryExportService 測試。
///
/// zip 驗證策略：unit test 跑在模擬器裡（不能 spawn `unzip`），所以這裡
/// 驗 zip 的「結構」——magic bytes、central directory 記錄、store method、
/// CRC——並利用 store-only（method 0 資料＝原文）直接從 zip 抽 payload 做
/// 端到端比對；真 `unzip -t` 在 host 端驗證階段對模擬器產物實測。
@MainActor
final class DiaryExportServiceTests: XCTestCase {

    // MARK: - Test helpers

    /// 執行緒安全的小收集箱（progress callback 是 @Sendable）。
    private final class Locked<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: T
        init(_ value: T) { storage = value }
        var value: T {
            lock.lock(); defer { lock.unlock() }
            return storage
        }
        func mutate(_ body: (inout T) -> Void) {
            lock.lock(); defer { lock.unlock() }
            body(&storage)
        }
    }

    private func makeItem(
        text: String = "測試日記",
        mood: String = "happy",
        audio: Data? = Data(repeating: 0xAB, count: 64),
        photos: [Data] = [],
        date: Date = Date(timeIntervalSince1970: 1_753_920_000) // 2025-07-31 前後
    ) -> DiaryExportItem {
        DiaryExportItem(
            id: UUID(),
            date: date,
            text: text,
            mood: mood,
            audioDuration: 41,
            audioData: audio,
            photos: photos
        )
    }

    /// central directory 一筆記錄的解析結果。
    private struct ZipRecord {
        let name: String
        let flags: UInt16
        let method: UInt16
        let crc: UInt32
        let compressedSize: UInt32
        let uncompressedSize: UInt32
        let localHeaderOffset: UInt32
    }

    private func readLE16(_ data: Data, _ offset: Int) -> UInt16 {
        UInt16(data[data.startIndex + offset])
            | UInt16(data[data.startIndex + offset + 1]) << 8
    }

    private func readLE32(_ data: Data, _ offset: Int) -> UInt32 {
        UInt32(readLE16(data, offset)) | UInt32(readLE16(data, offset + 2)) << 16
    }

    /// 解析 EOCD ＋ central directory（無 comment 的 zip：EOCD 固定在末端 22 bytes）。
    private func parseZip(_ data: Data) throws -> (records: [ZipRecord], eocdEntryCount: Int) {
        XCTAssertGreaterThanOrEqual(data.count, 22, "zip 至少要有 EOCD")
        let eocdOffset = data.count - 22
        XCTAssertEqual(readLE32(data, eocdOffset), 0x06054b50, "EOCD magic")
        let entryCount = Int(readLE16(data, eocdOffset + 10))
        let cdSize = Int(readLE32(data, eocdOffset + 12))
        let cdOffset = Int(readLE32(data, eocdOffset + 16))
        XCTAssertEqual(cdOffset + cdSize, eocdOffset, "central directory 應緊接在資料區之後、EOCD 之前")

        var records: [ZipRecord] = []
        var cursor = cdOffset
        for _ in 0..<entryCount {
            XCTAssertEqual(readLE32(data, cursor), 0x02014b50, "central directory magic")
            let flags = readLE16(data, cursor + 8)
            let method = readLE16(data, cursor + 10)
            let crc = readLE32(data, cursor + 16)
            let compressed = readLE32(data, cursor + 20)
            let uncompressed = readLE32(data, cursor + 24)
            let nameLen = Int(readLE16(data, cursor + 28))
            let extraLen = Int(readLE16(data, cursor + 30))
            let commentLen = Int(readLE16(data, cursor + 32))
            let localOffset = readLE32(data, cursor + 42)
            let nameStart = data.startIndex + cursor + 46
            let name = String(decoding: data[nameStart..<nameStart + nameLen], as: UTF8.self)
            records.append(ZipRecord(
                name: name, flags: flags, method: method, crc: crc,
                compressedSize: compressed, uncompressedSize: uncompressed,
                localHeaderOffset: localOffset
            ))
            cursor += 46 + nameLen + extraLen + commentLen
        }
        return (records, entryCount)
    }

    /// store-only zip：直接從 local header 後抽原文 payload。
    private func extractPayload(_ data: Data, record: ZipRecord) -> Data {
        let offset = Int(record.localHeaderOffset)
        XCTAssertEqual(readLE32(data, offset), 0x04034b50, "local header magic")
        let nameLen = Int(readLE16(data, offset + 26))
        let extraLen = Int(readLE16(data, offset + 28))
        let start = data.startIndex + offset + 30 + nameLen + extraLen
        return Data(data[start..<start + Int(record.compressedSize)])
    }

    // MARK: - 空日記擋

    func testExportWithNoEntriesThrows() {
        XCTAssertThrowsError(
            try DiaryExportService.export(childName: "阿倢", items: [])
        ) { error in
            XCTAssertTrue(error is DiaryExportError)
        }
    }

    // MARK: - zip 結構

    func testZipStructureMagicCentralDirectoryAndPayloads() throws {
        let photo = Data(repeating: 0xCD, count: 128)
        let audio1 = Data(repeating: 0xAB, count: 300)
        let items = [
            makeItem(text: "第一篇", mood: "happy", audio: audio1, photos: [photo],
                     date: Date(timeIntervalSince1970: 1_753_000_000)),
            makeItem(text: "第二篇", mood: "", audio: Data(repeating: 0xEF, count: 200),
                     date: Date(timeIntervalSince1970: 1_753_500_000)),
        ]
        let now = Date()
        let progressLog = Locked<[[Int]]>([])
        let zipURL = try DiaryExportService.export(
            childName: "阿倢", items: items, now: now
        ) { done, total in
            progressLog.mutate { $0.append([done, total]) }
        }
        defer { try? FileManager.default.removeItem(at: zipURL.deletingLastPathComponent()) }

        // 進度回呼：每篇一次、單調遞增。
        XCTAssertEqual(progressLog.value, [[1, 2], [2, 2]])

        let zipData = try Data(contentsOf: zipURL)

        // 1) 檔案開頭就是 local file header magic（PK\x03\x04）。
        XCTAssertEqual(readLE32(zipData, 0), 0x04034b50)

        // 2) central directory：5 個條目（2 音檔＋1 照片＋index.html＋日記.json）。
        let (records, eocdCount) = try parseZip(zipData)
        XCTAssertEqual(eocdCount, 5)
        XCTAssertEqual(records.count, 5)

        let folder = DiaryExportService.exportFolderName(childName: "阿倢", date: now)
        XCTAssertTrue(zipURL.lastPathComponent == "\(folder).zip")
        let names = Set(records.map(\.name))
        let expectedAudio1 = "\(folder)/media/" + DiaryExportService.audioFileName(
            index: 0, date: items[0].date, text: items[0].text)
        let expectedAudio2 = "\(folder)/media/" + DiaryExportService.audioFileName(
            index: 1, date: items[1].date, text: items[1].text)
        XCTAssertEqual(names, Set([
            "\(folder)/index.html",
            "\(folder)/日記.json",
            expectedAudio1,
            "\(folder)/media/001_p1.jpg",
            expectedAudio2,
        ]))

        // 3) 每筆都是 store（method 0）＋ UTF-8 檔名 flag（bit 11），
        //    且 compressed == uncompressed（無壓縮）。
        for record in records {
            XCTAssertEqual(record.method, 0, "\(record.name) 應為 store")
            XCTAssertEqual(record.flags & 0x0800, 0x0800, "\(record.name) 應設 UTF-8 flag")
            XCTAssertEqual(record.compressedSize, record.uncompressedSize)
        }

        // 4) payload 端到端：音檔原文 bytes 一致、CRC 記錄正確。
        let audioRecord = try XCTUnwrap(records.first { $0.name == expectedAudio1 })
        let payload = extractPayload(zipData, record: audioRecord)
        XCTAssertEqual(payload, audio1)
        XCTAssertEqual(audioRecord.crc, StoreZipWriter.crc32(audio1))
    }

    // MARK: - index.html

    func testIndexHTMLContainsCharsetCardsAndRelativePaths() {
        let items = [
            makeItem(text: "今天玩了<溜滑梯> & 畫畫", mood: "happy"),
            makeItem(text: "第二篇", mood: "sleepy"),
            makeItem(text: "", mood: ""),
        ]
        let html = DiaryExportService.makeIndexHTML(
            childName: "阿倢",
            entries: [
                (items[0], "media/001_2026-07-29.m4a", ["media/001_p1.jpg", "media/001_p2.jpg"]),
                (items[1], "media/002_2026-07-30.m4a", []),
                (items[2], nil, []),
            ],
            exportedAt: Date()
        )

        // 十年後開檔不亂碼的關鍵。
        XCTAssertTrue(html.contains("<meta charset=\"utf-8\">"))
        // 零外部資源／零 JS（十年後離線可開）。
        XCTAssertFalse(html.lowercased().contains("<script"))
        XCTAssertFalse(html.lowercased().contains("http://"))
        XCTAssertFalse(html.lowercased().contains("https://"))

        // 三篇日記三張卡。
        XCTAssertEqual(html.components(separatedBy: "class=\"entry\"").count - 1, 3)

        // 相對路徑直出（media/…），照片與音檔都在。
        XCTAssertTrue(html.contains("src=\"media/001_p1.jpg\""))
        XCTAssertTrue(html.contains("src=\"media/001_p2.jpg\""))
        XCTAssertTrue(html.contains("src=\"media/001_2026-07-29.m4a\""))
        XCTAssertTrue(html.contains("src=\"media/002_2026-07-30.m4a\""))
        // 第三篇無音檔：不應該出現空 src 的 audio。
        XCTAssertEqual(html.components(separatedBy: "<audio").count - 1, 2)

        // 文字 escape：原始 < > & 不得裸奔進 HTML。
        XCTAssertTrue(html.contains("今天玩了&lt;溜滑梯&gt; &amp; 畫畫"))
        XCTAssertFalse(html.contains("<溜滑梯>"))

        // 心情＝文字＋星號（happy → 開心、sleepy → 想睡；第三篇沒選不顯示）。
        XCTAssertEqual(html.components(separatedBy: "class=\"mood\"").count - 1, 2)
        XCTAssertTrue(html.contains("★"))
    }

    // MARK: - 日記.json roundtrip

    func testBackupJSONRoundTripThroughZip() throws {
        let photo = Data(repeating: 0x11, count: 32)
        let item = makeItem(text: "存起來的日記", mood: "sad", photos: [photo])
        let zipURL = try DiaryExportService.export(childName: "沛沛", items: [item])
        defer { try? FileManager.default.removeItem(at: zipURL.deletingLastPathComponent()) }

        let zipData = try Data(contentsOf: zipURL)
        let (records, _) = try parseZip(zipData)
        let jsonRecord = try XCTUnwrap(records.first { $0.name.hasSuffix("日記.json") })
        let jsonData = extractPayload(zipData, record: jsonRecord)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let document = try decoder.decode(DiaryBackupDocument.self, from: jsonData)

        XCTAssertEqual(document.format, "kidhabit-diary-backup")
        XCTAssertEqual(document.version, 1)
        XCTAssertEqual(document.childName, "沛沛")
        XCTAssertEqual(document.entries.count, 1)

        let entry = try XCTUnwrap(document.entries.first)
        XCTAssertEqual(entry.id, item.id)
        XCTAssertEqual(entry.text, "存起來的日記")
        XCTAssertEqual(entry.mood, "sad")
        XCTAssertEqual(entry.audioDuration, 41)
        XCTAssertEqual(entry.audioFile, "media/" + DiaryExportService.audioFileName(index: 0, date: item.date, text: item.text))
        XCTAssertEqual(entry.photoFiles, ["media/001_p1.jpg"])
        // ISO8601（秒精度）內的日期 roundtrip。
        XCTAssertEqual(
            entry.date.timeIntervalSince1970,
            item.date.timeIntervalSince1970.rounded(),
            accuracy: 1.0
        )

        // json 記錄的相對路徑真的存在於 zip。
        let names = Set(records.map(\.name))
        let folder = jsonRecord.name.replacingOccurrences(of: "/日記.json", with: "")
        XCTAssertTrue(names.contains("\(folder)/" + entry.audioFile!))
        XCTAssertTrue(names.contains("\(folder)/media/001_p1.jpg"))
    }

    // MARK: - 1.13 串流來源（ModelContainer → 逐篇臨時 context）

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

    /// 舊→新排序、逐篇讀得到媒體、mediaByteCount 與實際 byte 數一致，
    /// 且整條 export 走 source 版後 zip 裡的 payload 跟資料庫內容 byte 對 byte 相同。
    func testMakeSourceSortsOldestFirstAndExportsFromContainer() throws {
        let container = try makeInMemoryContainer()
        let context = ModelContext(container)

        let family = Family(name: "測試家庭", parentPIN: "0000")
        context.insert(family)
        let child = UserProfile(family: family, name: "阿倢", role: .child, avatarName: "face.smiling")
        context.insert(child)
        let bystander = UserProfile(family: family, name: "沛沛", role: .child, avatarName: "face.smiling")
        context.insert(bystander)

        // 亂序 insert：新的先進 context。
        let newerAudio = Data(repeating: 0xAA, count: 3_000)
        let newer = DiaryEntry(child: child, text: "新的", audioData: newerAudio, audioDuration: 5)
        newer.createdAt = Date(timeIntervalSince1970: 2_000_000)
        context.insert(newer)
        let olderPhoto = Data(repeating: 0xBB, count: 1_500)
        let older = DiaryEntry(child: child, text: "舊的")
        older.createdAt = Date(timeIntervalSince1970: 1_000_000)
        older.photos = [olderPhoto]
        context.insert(older)
        // 別的小孩的日記不能混進來
        context.insert(DiaryEntry(child: bystander, text: "別人的", audioData: Data(repeating: 1, count: 99)))
        try context.save()

        let source = try DiaryExportService.makeSource(childID: child.id, container: container)
        XCTAssertEqual(source.count, 2)
        let first = try source.item(0)
        let second = try source.item(1)
        XCTAssertEqual([first.text, second.text], ["舊的", "新的"])
        XCTAssertEqual(first.photos, [olderPhoto])
        XCTAssertNil(first.audioData)
        XCTAssertEqual(second.audioData, newerAudio)
        XCTAssertTrue(second.photos.isEmpty)

        XCTAssertEqual(
            try DiaryExportService.mediaByteCount(childID: child.id, container: container),
            Int64(newerAudio.count + olderPhoto.count)
        )
        XCTAssertEqual(try DiaryExportService.mediaByteCount(childID: bystander.id, container: container), 99)
        // 不存在的小孩 → 空來源
        XCTAssertEqual(try DiaryExportService.makeSource(childID: UUID(), container: container).count, 0)

        // 端到端：source 版 export → zip 內 payload 與 DB 內容一致
        let zipURL = try DiaryExportService.export(childName: "阿倢", source: source)
        defer { DiaryExportService.removeExport(at: zipURL) }
        let zipData = try Data(contentsOf: zipURL)
        let (records, count) = try parseZip(zipData)
        XCTAssertEqual(count, 4)   // 1 照片＋1 音檔＋index.html＋日記.json
        let photoRecord = try XCTUnwrap(records.first { $0.name.hasSuffix("/media/001_p1.jpg") })
        XCTAssertEqual(extractPayload(zipData, record: photoRecord), olderPhoto)
        let audioRecord = try XCTUnwrap(records.first { $0.name.hasSuffix(".m4a") })
        XCTAssertTrue(audioRecord.name.contains("002_"))
        XCTAssertEqual(extractPayload(zipData, record: audioRecord), newerAudio)
    }

    /// 匯出途中日記被刪 → 串流來源明確拋錯，且不留半成品目錄。
    func testSourceItemMissingThrowsAndExportLeavesNoWorkDirectory() throws {
        let container = try makeInMemoryContainer()
        let context = ModelContext(container)
        let family = Family(name: "測試家庭", parentPIN: "0000")
        context.insert(family)
        let child = UserProfile(family: family, name: "阿倢", role: .child, avatarName: "face.smiling")
        context.insert(child)
        let entry = DiaryEntry(child: child, text: "會被刪掉")
        context.insert(entry)
        try context.save()

        let source = try DiaryExportService.makeSource(childID: child.id, container: container)
        XCTAssertEqual(source.count, 1)
        context.delete(entry)
        try context.save()

        let before = Self.exportWorkDirectories()
        XCTAssertThrowsError(try DiaryExportService.export(childName: "阿倢", source: source)) { error in
            guard case DiaryExportError.entryMissing = error else {
                return XCTFail("應為 entryMissing，實際 \(error)")
            }
        }
        XCTAssertEqual(Self.exportWorkDirectories().subtracting(before), [],
                       "失敗的匯出不得留下 DiaryExport-* 半成品")
    }

    // MARK: - 1.13 串流：媒體逐篇釋放，不在記憶體累積

    /// 追蹤「同時活著的媒體 buffer 數」的計數器——Data 以 bytesNoCopy＋
    /// 自訂 deallocator 建立，被釋放時計數減一。舊版（items＋entries＋zip
    /// 三份並存）peak＝全部；串流版 peak＝一篇的媒體數。
    private final class LiveBufferCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var live = 0
        private(set) var peak = 0
        private(set) var created = 0

        func makeBuffer(bytes: Int, fill: UInt8) -> Data {
            let pointer = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: 16)
            pointer.initializeMemory(as: UInt8.self, repeating: fill, count: bytes)
            lock.lock()
            live += 1
            created += 1
            peak = max(peak, live)
            lock.unlock()
            return Data(bytesNoCopy: pointer, count: bytes, deallocator: .custom({ [self] p, _ in
                p.deallocate()
                self.lock.lock()
                self.live -= 1
                self.lock.unlock()
            }))
        }

        var liveCount: Int {
            lock.lock(); defer { lock.unlock() }
            return live
        }
    }

    func testExportStreamsMediaOneEntryAtATime() throws {
        let counter = LiveBufferCounter()
        let entryCount = 12
        let source = DiaryExportSource(count: entryCount) { index in
            DiaryExportItem(
                id: UUID(),
                date: Date(timeIntervalSince1970: 1_753_000_000 + Double(index) * 86_400),
                text: "第 \(index + 1) 篇",
                mood: "happy",
                audioDuration: 10,
                audioData: counter.makeBuffer(bytes: 256 * 1024, fill: UInt8(index)),
                photos: [counter.makeBuffer(bytes: 128 * 1024, fill: UInt8(index &+ 100))]
            )
        }
        let zipURL = try DiaryExportService.export(childName: "阿倢", source: source)
        defer { DiaryExportService.removeExport(at: zipURL) }

        XCTAssertEqual(counter.created, entryCount * 2)
        XCTAssertLessThanOrEqual(counter.peak, 2, "同時活著的媒體 buffer 不得超過一篇的量（音檔＋照片）")
        XCTAssertEqual(counter.liveCount, 0, "匯出結束後所有媒體 buffer 都要已釋放")

        // 產物仍完整：每篇一個音檔＋一張照片＋index.html＋日記.json
        let zipData = try Data(contentsOf: zipURL)
        let (records, count) = try parseZip(zipData)
        XCTAssertEqual(count, entryCount * 2 + 2)
        let lastPhoto = try XCTUnwrap(records.first { $0.name.hasSuffix("/media/012_p1.jpg") })
        XCTAssertEqual(lastPhoto.uncompressedSize, 128 * 1024)
        XCTAssertEqual(extractPayload(zipData, record: lastPhoto).first, UInt8(11 &+ 100))
    }

    /// 串流 zip writer 與記憶體版產物 byte 對 byte 相同（同一個 ArchiveBuilder）。
    func testStreamingZipWriterMatchesInMemoryWriter() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("zip-equivalence-\(UUID().uuidString)", isDirectory: true)
        let staging = root.appendingPathComponent("資料夾", isDirectory: true)
        try FileManager.default.createDirectory(
            at: staging.appendingPathComponent("media"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // 大於一個 chunk（1 MB）的檔，逼串流版走多塊 CRC／多塊拷貝
        let big = Data((0..<(StoreZipWriter.chunkSize + 12_345)).map { UInt8(truncatingIfNeeded: $0 &* 7) })
        try big.write(to: staging.appendingPathComponent("media/big.bin"))
        try Data("你好".utf8).write(to: staging.appendingPathComponent("index.html"))
        try Data().write(to: staging.appendingPathComponent("空.txt"))

        let streamed = root.appendingPathComponent("out.zip")
        try StoreZipWriter.archive(directory: staging, rootFolderName: "資料夾", to: streamed)
        let inMemory = try StoreZipWriter.archive(directory: staging, rootFolderName: "資料夾")
        XCTAssertEqual(try Data(contentsOf: streamed), inMemory)

        let (records, count) = try parseZip(inMemory)
        XCTAssertEqual(count, 3)
        let bigRecord = try XCTUnwrap(records.first { $0.name == "資料夾/media/big.bin" })
        XCTAssertEqual(bigRecord.crc, StoreZipWriter.crc32(big))
        XCTAssertEqual(try StoreZipWriter.crc32(contentsOf: staging.appendingPathComponent("media/big.bin")),
                       StoreZipWriter.crc32(big))
        XCTAssertEqual(extractPayload(inMemory, record: bigRecord), big)
    }

    // MARK: - 1.13 暫存清理

    private static func exportWorkDirectories() -> Set<String> {
        let tmp = FileManager.default.temporaryDirectory
        let names = (try? FileManager.default.contentsOfDirectory(atPath: tmp.path)) ?? []
        return Set(names.filter { $0.hasPrefix(DiaryExportService.workDirectoryPrefix) })
    }

    func testFailedExportRemovesWorkDirectory() throws {
        let before = Self.exportWorkDirectories()
        struct Boom: Error {}
        let source = DiaryExportSource(count: 3) { index in
            if index == 1 { throw Boom() }
            return DiaryExportItem(
                id: UUID(), date: Date(), text: "ok", mood: "", audioDuration: 1,
                audioData: Data([1, 2, 3]), photos: []
            )
        }
        XCTAssertThrowsError(try DiaryExportService.export(childName: "阿倢", source: source)) { error in
            XCTAssertTrue(error is Boom)
        }
        XCTAssertEqual(Self.exportWorkDirectories().subtracting(before), [])
    }

    func testRemoveExportDeletesWholeWorkDirectoryButNothingElse() throws {
        let zipURL = try DiaryExportService.export(childName: "阿倢", items: [makeItem()])
        let workRoot = zipURL.deletingLastPathComponent()
        XCTAssertTrue(workRoot.lastPathComponent.hasPrefix(DiaryExportService.workDirectoryPrefix))
        XCTAssertTrue(FileManager.default.fileExists(atPath: zipURL.path))

        DiaryExportService.removeExport(at: zipURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: workRoot.path))

        // 不是本服務的路徑：不碰
        let stranger = FileManager.default.temporaryDirectory
            .appendingPathComponent("stranger-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stranger, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: stranger) }
        let strangerFile = stranger.appendingPathComponent("x.zip")
        try Data([0]).write(to: strangerFile)
        DiaryExportService.removeExport(at: strangerFile)
        XCTAssertTrue(FileManager.default.fileExists(atPath: strangerFile.path))
    }

    func testRemoveStaleExportsSweepsLeftoversButKeepsCurrent() throws {
        let sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("stale-sandbox-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }
        let prefix = DiaryExportService.workDirectoryPrefix
        let current = sandbox.appendingPathComponent("\(prefix)current", isDirectory: true)
        let stale1 = sandbox.appendingPathComponent("\(prefix)stale1", isDirectory: true)
        let stale2 = sandbox.appendingPathComponent("\(prefix)stale2", isDirectory: true)
        let other = sandbox.appendingPathComponent("Other-thing", isDirectory: true)
        for dir in [current, stale1, stale2, other] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data([1]).write(to: dir.appendingPathComponent("a.zip"))
        }

        let removed = DiaryExportService.removeStaleExports(
            in: sandbox, keeping: current.appendingPathComponent("a.zip"))
        XCTAssertEqual(removed, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: current.path), "正在分享的那份要留著")
        XCTAssertFalse(FileManager.default.fileExists(atPath: stale1.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: stale2.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path), "非匯出目錄不碰")

        // 沒有要保留的 → 全掃
        XCTAssertEqual(DiaryExportService.removeStaleExports(in: sandbox), 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: current.path))
        // 不存在的目錄 → 0，不炸
        XCTAssertEqual(DiaryExportService.removeStaleExports(in: sandbox.appendingPathComponent("nope")), 0)
    }

    // MARK: - 檔名

    func testFileAndFolderNaming() {
        // 名字帶路徑非法字元 → 連字號。
        XCTAssertEqual(DiaryExportService.sanitizeFileName("阿/倢:壞\\名"), "阿-倢-壞-名")
        XCTAssertEqual(DiaryExportService.sanitizeFileName("  "), "-")

        // 資料夾名：{名}的日記_{yyyyMMdd}（zh-Hant 測試環境）。
        let date = Date(timeIntervalSince1970: 1_753_920_000)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd"
        let folder = DiaryExportService.exportFolderName(childName: "阿倢", date: date)
        XCTAssertTrue(folder.hasSuffix("_" + formatter.string(from: date)), "資料夾名要以 _yyyyMMdd 結尾：\(folder)")
        XCTAssertTrue(folder.contains("阿倢"), "資料夾名要含小孩名：\(folder)")

        // 音檔名：NNN_yyyy-MM-dd.m4a（序號 1 起）。
        formatter.dateFormat = "yyyy-MM-dd"
        XCTAssertEqual(
            DiaryExportService.audioFileName(index: 0, date: date),
            "001_" + formatter.string(from: date) + ".m4a"
        )
        XCTAssertEqual(
            DiaryExportService.audioFileName(index: 11, date: date),
            "012_" + formatter.string(from: date) + ".m4a"
        )
    }

    // MARK: - 音檔名帶日記開頭（手機上要能一眼認出哪篇）

    /// iOS「檔案」App 預覽 HTML 不播放媒體，家長只能進 media 資料夾點檔案聽，
    /// 所以檔名要看得懂：序號_日期_日記開頭。
    func testAudioFileNameIncludesTextHint() {
        let date = Date(timeIntervalSince1970: 1_785_000_000)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let day = formatter.string(from: date)

        XCTAssertEqual(
            DiaryExportService.audioFileName(
                index: 0, date: date, text: "今天上直排輪課，有人欺負我。"),
            "001_\(day)_今天上直排輪課有人欺負我.m4a"
        )
        // 純錄音（沒有文字）→ 維持「序號_日期」
        XCTAssertEqual(
            DiaryExportService.audioFileName(index: 0, date: date, text: ""),
            "001_\(day).m4a"
        )
        XCTAssertEqual(
            DiaryExportService.audioFileName(index: 0, date: date, text: "   \n  "),
            "001_\(day).m4a"
        )
    }

    func testAudioNameHint() {
        // 標點與空白去掉、限 12 字
        XCTAssertEqual(
            DiaryExportService.audioNameHint(from: "今天，好開心！我去了公園玩溜滑梯還吃冰"),
            "今天好開心我去了公園玩溜滑"
                .prefix(12).description
        )
        // 換行不進檔名
        XCTAssertEqual(DiaryExportService.audioNameHint(from: "第一行\n第二行"), "第一行第二行")
        // 路徑非法字元被淨化，不會做出壞檔名
        XCTAssertFalse(DiaryExportService.audioNameHint(from: "a/b:c\\d").contains("/"))
        XCTAssertFalse(DiaryExportService.audioNameHint(from: "a/b:c\\d").contains(":"))
        // 英文日記也可用
        XCTAssertEqual(DiaryExportService.audioNameHint(from: "I went to the park."), "Iwenttothepa")
        XCTAssertEqual(DiaryExportService.audioNameHint(from: ""), "")
    }

    // MARK: - StoreZipWriter 低階（中文檔名＋空檔案）

    func testZipWriterHandlesEmptyFileAndCJKNames() throws {
        let entries = [
            StoreZipWriter.Entry(path: "資料夾/空檔.txt", data: Data(), modDate: Date()),
            StoreZipWriter.Entry(path: "資料夾/內容.bin", data: Data([1, 2, 3]), modDate: Date()),
        ]
        let zip = try StoreZipWriter.archive(entries: entries)
        let (records, count) = try parseZip(zip)
        XCTAssertEqual(count, 2)
        XCTAssertEqual(Set(records.map(\.name)), Set(["資料夾/空檔.txt", "資料夾/內容.bin"]))
        let empty = try XCTUnwrap(records.first { $0.name == "資料夾/空檔.txt" })
        XCTAssertEqual(empty.uncompressedSize, 0)
        XCTAssertEqual(empty.crc, 0, "空檔 CRC32 應為 0")
        let payload = extractPayload(zip, record: try XCTUnwrap(records.first { $0.name == "資料夾/內容.bin" }))
        XCTAssertEqual(payload, Data([1, 2, 3]))
    }
}
