import Foundation
import SwiftData

// 1.11 匯出批：日記備份匯出。
//
// 把一個小孩的全部語音日記打包成一個 zip：
//   {小孩名}的日記_{yyyyMMdd}/
//     index.html          離線單頁相簿（自包含 CSS、零外部資源、零 JS）
//     日記.json            結構化備份（供未來重匯入）
//     media/001_2026-07-31.m4a   原聲（AAC，錄音時已壓縮）
//     media/001_p1.jpg           拍立得照片（JPEG，已壓縮）
//
// zip 用手寫的 store-only writer（method 0 無壓縮）——m4a / jpg 本來就是
// 壓縮格式，再 deflate 一次只浪費電；store-only 讓 writer 縮到 ~150 行、
// 零依賴，產物任何解壓工具（含 iOS 檔案 App、macOS 雙擊）都認得。
//
// 1.13 記憶體修復：整條管線改成**串流**——
//   * 來源逐篇提供（DiaryExportSource），每篇媒體落檔後立刻釋放；
//     從 SwiftData 讀時每篇開一個用完即丟的 ModelContext（externalStorage
//     blob 一經存取就常駐在 model 物件上，丟 context 是唯一不累積的辦法）。
//   * zip 逐檔追加寫進 FileHandle（1 MB 一塊算 CRC、再逐塊拷貝），
//     記憶體只剩一塊 buffer＋central directory。
//   峰值 ≈ 一篇日記的媒體量，與日記總量無關（舊版＝items＋entries＋zip
//   三份並存，100 篇 × 2 MB 實測 Δ400 MB）。
//   * 失敗＝整個工作目錄清掉；成功的 zip 由備份頁在分享結束（離開頁面）
//     或下一次匯出時刪除；舊殘留由 removeStaleExports 掃掉。
//
// 同步範圍鐵則不變：這裡只「讀」DiaryEntry 落檔，SnapshotSchema／
// SnapshotMergeService 零接觸。

// MARK: - Sendable payload

/// 匯出用的日記快照（plain struct）。@Model 不可跨 actor，所以要落檔的
/// 欄位抽成 Sendable payload。1.13：`audioData`／`photos` 只在「這一篇
/// 正在落檔」的瞬間存在——寫進 media/ 之後整個 item 就丟掉，HTML／JSON
/// 階段用的是去掉媒體的 `withoutMedia` 副本。
struct DiaryExportItem: Sendable {
    let id: UUID
    let date: Date
    let text: String
    /// 心情 raw string（"happy"…；"" = 沒選）。
    let mood: String
    let audioDuration: Double
    let audioData: Data?
    let photos: [Data]

    /// 去掉媒體的 metadata 副本（index.html／日記.json 只需要這些）。
    var withoutMedia: DiaryExportItem {
        DiaryExportItem(
            id: id, date: date, text: text, mood: mood,
            audioDuration: audioDuration, audioData: nil, photos: []
        )
    }
}

/// 串流來源：逐篇提供 DiaryExportItem（舊→新）。`item(index)` 在匯出
/// 執行的那條執行緒上被呼叫，回傳的 payload 用完即釋放。
struct DiaryExportSource: Sendable {
    let count: Int
    let item: @Sendable (Int) throws -> DiaryExportItem

    init(count: Int, item: @escaping @Sendable (Int) throws -> DiaryExportItem) {
        self.count = count
        self.item = item
    }

    /// 陣列來源（單元測試／小量）。
    init(items: [DiaryExportItem]) {
        self.count = items.count
        self.item = { items[$0] }
    }
}

// MARK: - JSON 備份格式

/// 日記.json 的頂層文件——結構化備份，供未來版本重匯入。
/// `format` 是識別欄位：重匯入靠內容識別，不靠檔名。
struct DiaryBackupDocument: Codable {
    var format: String = "kidhabit-diary-backup"
    var version: Int = 1
    let childName: String
    let exportedAt: Date
    let entries: [DiaryBackupEntry]
}

struct DiaryBackupEntry: Codable {
    let id: UUID
    let date: Date
    let text: String
    let mood: String
    let audioDuration: Double
    /// zip 內相對路徑（"media/001_2026-07-31.m4a"）；純文字日記為 nil。
    let audioFile: String?
    /// zip 內相對路徑（["media/001_p1.jpg", …]），保序。
    let photoFiles: [String]
}

// MARK: - Errors

enum DiaryExportError: LocalizedError {
    case noEntries
    /// 串流來源在某一篇讀不到資料（匯出途中日記被刪）。
    case entryMissing

    var errorDescription: String? {
        switch self {
        case .noEntries:
            return String(localized: "沒有可匯出的日記。")
        case .entryMissing:
            return String(localized: "日記在匯出途中被更動了，請再試一次。")
        }
    }
}

// MARK: - Service

enum DiaryExportService {

    /// tmp 下匯出工作目錄的前綴（清理時靠它辨認）。
    static let workDirectoryPrefix = "DiaryExport-"

    // MARK: 來源

    /// 1.13 串流來源：從 ModelContainer 逐篇讀。可在任意執行緒呼叫
    /// （ModelContainer 是 Sendable；每次 `item(index)` 開一個臨時
    /// ModelContext，讀完媒體就隨 context 一起釋放）。metadata（id＋舊→新
    /// 排序）在這裡先用一個 context 抓好，跨 context 只帶 id。
    nonisolated static func makeSource(childID: UUID, container: ModelContainer) throws -> DiaryExportSource {
        let ids = try entryIDsOldestFirst(childID: childID, container: container)
        return DiaryExportSource(count: ids.count) { index in
            let context = ModelContext(container)
            context.autosaveEnabled = false
            guard let entry = try fetchEntry(id: ids[index], in: context) else {
                throw DiaryExportError.entryMissing
            }
            return DiaryExportItem(
                id: entry.id,
                date: entry.date,
                text: entry.text,
                mood: entry.mood,
                audioDuration: entry.audioDuration,
                audioData: entry.audioData,
                photos: entry.photos
            )
        }
    }

    /// 小孩的媒體總 byte 數（音檔＋照片）。1.13：備份頁統計改在背景
    /// 逐篇算——每篇一個臨時 context，主 context 的 model 物件完全不碰
    /// externalStorage blob。
    nonisolated static func mediaByteCount(childID: UUID, container: ModelContainer) throws -> Int64 {
        var total: Int64 = 0
        for id in try entryIDsOldestFirst(childID: childID, container: container) {
            let context = ModelContext(container)
            context.autosaveEnabled = false
            guard let entry = try fetchEntry(id: id, in: context) else { continue }
            total += Int64(entry.audioData?.count ?? 0)
            total += Int64(entry.photos.reduce(0) { $0 + $1.count })
        }
        return total
    }

    /// 小孩的日記 id，舊→新。只讀 metadata（關係＋createdAt），不碰 blob。
    nonisolated private static func entryIDsOldestFirst(
        childID: UUID, container: ModelContainer
    ) throws -> [UUID] {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let descriptor = FetchDescriptor<UserProfile>(predicate: #Predicate { $0.id == childID })
        guard let child = try context.fetch(descriptor).first else { return [] }
        return (child.diaryEntries ?? [])
            .sorted { $0.createdAt < $1.createdAt }
            .map(\.id)
    }

    nonisolated private static func fetchEntry(id: UUID, in context: ModelContext) throws -> DiaryEntry? {
        var descriptor = FetchDescriptor<DiaryEntry>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    // MARK: 匯出

    /// 陣列版（單元測試／小量）：等同把 items 包成 DiaryExportSource。
    static func export(
        childName: String,
        items: [DiaryExportItem],
        now: Date = Date(),
        progress: (@Sendable (Int, Int) -> Void)? = nil
    ) throws -> URL {
        try export(childName: childName, source: DiaryExportSource(items: items), now: now, progress: progress)
    }

    /// 產出備份 zip，回傳 zip URL（在 tmp 下的獨立工作目錄
    /// `DiaryExport-<uuid>/`）。可在任意 executor 上跑；`progress(done, total)`
    /// 每落完一篇日記的檔案回呼一次。
    ///
    /// 記憶體：串流（見檔頭）。失敗：整個工作目錄清掉再拋錯，不留半成品。
    static func export(
        childName: String,
        source: DiaryExportSource,
        now: Date = Date(),
        progress: (@Sendable (Int, Int) -> Void)? = nil
    ) throws -> URL {
        guard source.count > 0 else { throw DiaryExportError.noEntries }

        let folderName = exportFolderName(childName: childName, date: now)
        let workRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(workDirectoryPrefix)\(UUID().uuidString)", isDirectory: true)
        do {
            return try writeExport(
                childName: childName, folderName: folderName, workRoot: workRoot,
                source: source, now: now, progress: progress
            )
        } catch {
            // 1.13：失敗不留半成品（舊版失敗會留下 media/ 半目錄，重複匯出疊加）。
            try? FileManager.default.removeItem(at: workRoot)
            throw error
        }
    }

    private static func writeExport(
        childName: String,
        folderName: String,
        workRoot: URL,
        source: DiaryExportSource,
        now: Date,
        progress: (@Sendable (Int, Int) -> Void)?
    ) throws -> URL {
        let stagingDir = workRoot.appendingPathComponent(folderName, isDirectory: true)
        let mediaDir = stagingDir.appendingPathComponent("media", isDirectory: true)
        try FileManager.default.createDirectory(at: mediaDir, withIntermediateDirectories: true)

        // 1) media 逐篇落檔（001 起、舊→新）——item 用完即丟，只留相對路徑。
        var mediaFiles: [(item: DiaryExportItem, audio: String?, photos: [String])] = []
        mediaFiles.reserveCapacity(source.count)
        for index in 0..<source.count {
            let (meta, audioPath, photoPaths) = try writeMedia(
                item: source.item(index), index: index, stagingDir: stagingDir
            )
            mediaFiles.append((meta, audioPath, photoPaths))
            progress?(index + 1, source.count)
        }

        // 2) index.html：離線相簿（文案取匯出當下 app 語言）。
        let html = makeIndexHTML(
            childName: childName,
            entries: mediaFiles.map { ($0.item, $0.audio, $0.photos) },
            exportedAt: now
        )
        try Data(html.utf8).write(to: stagingDir.appendingPathComponent("index.html"))

        // 3) 日記.json：結構化備份。
        let document = DiaryBackupDocument(
            childName: childName,
            exportedAt: now,
            entries: mediaFiles.map { file in
                DiaryBackupEntry(
                    id: file.item.id,
                    date: file.item.date,
                    text: file.item.text,
                    mood: file.item.mood,
                    audioDuration: file.item.audioDuration,
                    audioFile: file.audio,
                    photoFiles: file.photos
                )
            }
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(document).write(to: stagingDir.appendingPathComponent("日記.json"))

        // 4) 打包 zip（staging 目錄遞迴收檔 → 串流 store-only writer 直寫檔案）。
        let zipURL = workRoot.appendingPathComponent("\(folderName).zip")
        try StoreZipWriter.archive(directory: stagingDir, rootFolderName: folderName, to: zipURL)

        // staging 檔案已進 zip，原地清掉省一份空間（zip 留著給分享）。
        try? FileManager.default.removeItem(at: stagingDir)
        return zipURL
    }

    /// 一篇日記的媒體落檔；回傳去掉媒體的 metadata＋相對路徑。
    /// 這個函數一 return，item 裡的 blob 就沒有人持有了。
    private static func writeMedia(
        item: DiaryExportItem, index: Int, stagingDir: URL
    ) throws -> (DiaryExportItem, String?, [String]) {
        var audioPath: String? = nil
        if let audioData = item.audioData {
            let name = "media/\(audioFileName(index: index, date: item.date, text: item.text))"
            try audioData.write(to: stagingDir.appendingPathComponent(name))
            audioPath = name
        }
        var photoPaths: [String] = []
        for (photoIndex, photoData) in item.photos.enumerated() {
            let name = "media/\(String(format: "%03d", index + 1))_p\(photoIndex + 1).jpg"
            try photoData.write(to: stagingDir.appendingPathComponent(name))
            photoPaths.append(name)
        }
        return (item.withoutMedia, audioPath, photoPaths)
    }

    // MARK: 暫存清理（1.13）

    /// 刪掉某次匯出的整個工作目錄（zip 的上層 `DiaryExport-<uuid>/`）。
    /// 分享結束（離開備份頁）、換人、重新匯出時呼叫。非本服務的路徑不碰。
    static func removeExport(at zipURL: URL) {
        let root = zipURL.deletingLastPathComponent()
        guard root.lastPathComponent.hasPrefix(workDirectoryPrefix) else { return }
        try? FileManager.default.removeItem(at: root)
    }

    /// 掃掉 tmp 下所有殘留的匯出工作目錄（上次沒分享完就關 app、失敗的
    /// 半成品、連按兩次留下的重複備份…）。`keeping`：目前還在用的那份
    /// zip（備份頁正顯示分享鈕）不動。回傳刪掉的目錄數。
    @discardableResult
    static func removeStaleExports(
        in directory: URL = FileManager.default.temporaryDirectory,
        keeping current: URL? = nil
    ) -> Int {
        let keepPath = current?.deletingLastPathComponent().standardizedFileURL.path
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else {
            return 0
        }
        var removed = 0
        for name in names where name.hasPrefix(workDirectoryPrefix) {
            let url = directory.appendingPathComponent(name, isDirectory: true)
            if url.standardizedFileURL.path == keepPath { continue }
            if (try? FileManager.default.removeItem(at: url)) != nil { removed += 1 }
        }
        return removed
    }

    // MARK: - 檔名

    /// 「{小孩名}的日記_{yyyyMMdd}」——名字先清掉路徑非法字元。
    /// 前綴走 String Catalog（匯出當下語言快照）。
    static func exportFolderName(childName: String, date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd"
        let title = String(localized: "\(sanitizeFileName(childName))的日記")
        return "\(title)_\(formatter.string(from: date))"
    }

    /// 檔名淨化：路徑分隔與冒號換成連字號（別的字元交給檔案系統）。
    static func sanitizeFileName(_ name: String) -> String {
        let cleaned = name
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: "\\", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "-" : cleaned
    }

    /// 「001_2026-07-31_今天上直排輪課.m4a」——序號 1 起（舊→新）＋日期
    /// （固定 en_US_POSIX，檔名要跨 locale 穩定）＋日記開頭幾個字。
    ///
    /// 為什麼要塞日記開頭：**iOS「檔案」App 預覽 HTML 時不播放媒體**
    /// （實測 QuickLook 限制，改成 data URI 內嵌也一樣），所以家長在手機上
    /// 只能進 media 資料夾一個一個點來聽。檔名帶上開頭幾個字，才能一眼
    /// 認出哪篇是哪篇；在電腦上打開 index.html 則可直接播放。
    static func audioFileName(index: Int, date: Date, text: String = "") -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        var name = String(format: "%03d", index + 1) + "_\(formatter.string(from: date))"
        let hint = audioNameHint(from: text)
        if !hint.isEmpty { name += "_\(hint)" }
        return name + ".m4a"
    }

    /// 取日記開頭當檔名提示：去換行、砍標點、限 12 個字元。
    /// 空日記（純錄音）回空字串——檔名就維持「序號_日期」。
    static func audioNameHint(from text: String) -> String {
        let stripped = text
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stripped.isEmpty else { return "" }
        let dropped = CharacterSet.punctuationCharacters
            .union(.symbols)
            .union(CharacterSet(charactersIn: "，。、！？；：「」『』（）…—"))
        let cleaned = String(stripped.unicodeScalars.filter { !dropped.contains($0) })
            .replacingOccurrences(of: " ", with: "")
        return String(sanitizeFileName(cleaned).prefix(12))
    }

    // MARK: - index.html

    /// 離線單頁相簿。十年後雙擊就能開：單一 HTML、自包含 CSS、零 JS、
    /// 零外部資源；<meta charset="utf-8"> 保中文不亂碼。
    /// doodle 風：cream 底、粗框卡、硬偏移影、拍立得照片、心情=文字＋★。
    static func makeIndexHTML(
        childName: String,
        entries: [(item: DiaryExportItem, audioFile: String?, photoFiles: [String])],
        exportedAt: Date
    ) -> String {
        let title = escapeHTML(String(localized: "\(childName)的日記"))
        let countLabel = escapeHTML(String(localized: "共 \(entries.count) 篇"))
        let exportedLabel = escapeHTML(String(localized:
            "匯出於 \(exportedAt.formatted(date: .long, time: .omitted))"))
        let appName = escapeHTML(String(localized: "點點任務"))
        // iPhone／iPad 的「檔案」App 預覽 HTML 時不播放媒體（QuickLook 限制，
        // 實測改成 data URI 內嵌也一樣），所以要告訴家長手機上去哪聽。
        let audioHint = escapeHTML(String(localized:
            "在電腦上打開這一頁，錄音可以直接播放。在 iPhone、iPad 上請打開 media 資料夾，點錄音檔就能聽（檔名是日期＋日記開頭）。"))

        var cards: [String] = []
        for (index, entry) in entries.enumerated() {
            let dateLabel = escapeHTML(
                entry.item.date.formatted(date: .complete, time: .omitted))

            var moodHTML = ""
            if let mood = DiaryMood(rawValue: entry.item.mood) {
                moodHTML = "<span class=\"mood\">★ \(escapeHTML(mood.displayName))</span>"
            }

            var photosHTML = ""
            if !entry.photoFiles.isEmpty {
                let imgs = entry.photoFiles
                    .map { "<img src=\"\(escapeHTML($0))\" alt=\"\">" }
                    .joined(separator: "\n        ")
                photosHTML = "\n      <div class=\"photos\">\n        \(imgs)\n      </div>"
            }

            var audioHTML = ""
            if let audioFile = entry.audioFile {
                audioHTML = "\n      <audio controls preload=\"metadata\" src=\"\(escapeHTML(audioFile))\"></audio>"
            }

            var textHTML = ""
            if !entry.item.text.isEmpty {
                textHTML = "\n      <p class=\"text\">\(escapeHTML(entry.item.text))</p>"
            }

            cards.append("""
                <article class="entry" style="--tilt: \(index.isMultiple(of: 2) ? "-0.4deg" : "0.4deg")">
                  <header>
                    <span class="date">\(dateLabel)</span>
                    \(moodHTML)
                  </header>\(textHTML)\(photosHTML)\(audioHTML)
                </article>
                """)
        }

        let languageCode = Locale.current.language.minimalIdentifier

        return """
        <!DOCTYPE html>
        <html lang="\(languageCode)">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(title)</title>
        <style>
          :root {
            --paper: #FDF6E3;
            --card: #FFFDF7;
            --ink: #4A3B2A;
            --ink-soft: #8A7A66;
            --gold: #F7E6A0;
          }
          * { box-sizing: border-box; }
          body {
            margin: 0;
            padding: 28px 16px 60px;
            background: var(--paper);
            background-image: repeating-linear-gradient(
              transparent, transparent 30px, rgba(74, 59, 42, 0.055) 31px);
            color: var(--ink);
            font-family: "Yuanti TC", "YouYuan", "Hiragino Maru Gothic ProN",
              "PingFang TC", "Noto Sans TC", "Hiragino Sans", sans-serif;
            line-height: 1.65;
          }
          .book { max-width: 640px; margin: 0 auto; }
          h1 {
            font-size: 1.9rem;
            margin: 0 0 4px;
            letter-spacing: 0.02em;
          }
          .meta { color: var(--ink-soft); margin: 0 0 26px; font-size: 0.95rem; }
          .entry {
            background: var(--card);
            border: 3px solid var(--ink);
            border-radius: 18px;
            box-shadow: 5px 5px 0 rgba(74, 59, 42, 0.85);
            padding: 18px 20px 20px;
            margin: 0 0 26px;
            transform: rotate(var(--tilt, 0deg));
          }
          .entry header {
            display: flex;
            flex-wrap: wrap;
            align-items: center;
            gap: 10px;
            margin-bottom: 8px;
          }
          .date { font-weight: 700; font-size: 1.05rem; }
          .mood {
            background: var(--gold);
            border: 2px solid var(--ink);
            border-radius: 999px;
            padding: 1px 12px;
            font-size: 0.9rem;
            white-space: nowrap;
          }
          .text { margin: 8px 0 4px; white-space: pre-wrap; font-size: 1.05rem; }
          .photos {
            display: flex;
            flex-wrap: wrap;
            gap: 14px;
            margin: 14px 0 6px;
          }
          .photos img {
            width: 200px;
            max-width: 100%;
            height: auto;
            background: #FFFFFF;
            border: 2px solid rgba(74, 59, 42, 0.35);
            padding: 8px 8px 26px;
            box-shadow: 3px 3px 0 rgba(74, 59, 42, 0.25);
          }
          .photos img:nth-child(even) { transform: rotate(1.2deg); }
          .photos img:nth-child(odd) { transform: rotate(-1.2deg); }
          audio { width: 100%; margin-top: 12px; }
          .hint {
            background: rgba(255, 213, 79, 0.28);
            border: 1.5px solid rgba(74, 59, 42, 0.35);
            border-radius: 10px;
            padding: 10px 14px;
            font-size: 14px;
            line-height: 1.6;
            margin: 0 0 22px;
          }
          footer.page {
            text-align: center;
            color: var(--ink-soft);
            font-size: 0.85rem;
            margin-top: 40px;
          }
        </style>
        </head>
        <body>
        <div class="book">
          <h1>\(title)</h1>
          <p class="meta">\(countLabel)</p>
          <p class="hint">\(audioHint)</p>
        \(cards.joined(separator: "\n"))
          <footer class="page">\(appName) · \(exportedLabel)</footer>
        </div>
        </body>
        </html>
        """
    }

    /// 最小 HTML escape（&<>"'）；換行由 CSS pre-wrap 保留。
    static func escapeHTML(_ raw: String) -> String {
        raw.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }
}

// MARK: - Store-only zip writer

/// 手寫 zip writer，只支援 method 0（store，無壓縮）。
///
/// 為什麼手寫：iOS 沒有公開的 zip API（Compression 只有裸流），而備份內容
/// （m4a/jpg）本來就壓過，store-only 只需要 local file header ＋ central
/// directory ＋ EOCD 三種記錄，零依賴又能被所有解壓工具開啟。
/// 中文檔名一律以 UTF-8 寫入並設 general-purpose bit 11（UTF-8 flag）。
/// 單檔 4GB／65535 個條目的 zip64 門檻遠超日記備份的量級，超過就明確拋錯。
///
/// 1.13：`archive(directory:rootFolderName:to:)` 是串流版——逐檔讀、逐塊
/// 寫進 FileHandle；`archive(entries:)`（記憶體版）留給小量與單元測試，
/// 兩者共用同一個 ArchiveBuilder，產物 byte 對 byte 相同。
enum StoreZipWriter {

    struct Entry {
        /// zip 內相對路徑（"folder/media/001.m4a"），一律 "/" 分隔。
        let path: String
        let data: Data
        let modDate: Date
    }

    enum WriterError: Error {
        /// 單檔或整個 zip 超過 4 GB（zip64 不支援）。
        case tooLarge
        /// 條目數超過 65535。
        case tooManyEntries
    }

    /// 串流讀寫的區塊大小（1 MB）。
    static let chunkSize = 1 << 20

    /// 遞迴收整個資料夾（檔案按路徑排序，產物 deterministic），
    /// zip 內路徑以 `rootFolderName/` 開頭，**直接寫進 `destination`**。
    /// 記憶體：一塊 chunk＋central directory，與檔案總量無關。
    static func archive(directory: URL, rootFolderName: String, to destination: URL) throws {
        let files = try regularFiles(in: directory, rootFolderName: rootFolderName)
        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let handle = try FileHandle(forWritingTo: destination)
        defer { try? handle.close() }
        var sink = FileHandleSink(handle: handle)
        var builder = ArchiveBuilder()
        for file in files {
            let size = try fileSize(of: file.url)
            let crc = try crc32(contentsOf: file.url)
            try builder.beginEntry(path: file.path, size: size, crc: crc, modDate: file.modDate, into: &sink)
            try copyContents(of: file.url, into: &sink)
            if let error = sink.error { throw error }
        }
        try builder.finish(into: &sink)
        if let error = sink.error { throw error }
        try handle.synchronize()
    }

    /// 記憶體版（小量／單元測試）。
    static func archive(entries: [Entry]) throws -> Data {
        var sink = DataSink()
        var builder = ArchiveBuilder()
        for entry in entries {
            try builder.beginEntry(
                path: entry.path, size: entry.data.count, crc: crc32(entry.data),
                modDate: entry.modDate, into: &sink
            )
            sink.write(entry.data)
        }
        try builder.finish(into: &sink)
        return sink.data
    }

    /// 舊簽名相容：遞迴收檔後整份在記憶體組好。**只給小量用**——大量
    /// 請走 `archive(directory:rootFolderName:to:)`。
    static func archive(directory: URL, rootFolderName: String) throws -> Data {
        var entries: [Entry] = []
        for file in try regularFiles(in: directory, rootFolderName: rootFolderName) {
            entries.append(Entry(path: file.path, data: try Data(contentsOf: file.url), modDate: file.modDate))
        }
        return try archive(entries: entries)
    }

    // MARK: internals — 檔案走訪

    private struct FileRecord {
        let path: String
        let url: URL
        let modDate: Date
    }

    private static func regularFiles(in directory: URL, rootFolderName: String) throws -> [FileRecord] {
        var files: [FileRecord] = []
        let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey]
        if let enumerator = FileManager.default.enumerator(
            at: directory, includingPropertiesForKeys: keys) {
            for case let fileURL as URL in enumerator {
                let values = try fileURL.resourceValues(forKeys: Set(keys))
                guard values.isRegularFile == true else { continue }
                let relative = fileURL.path.replacingOccurrences(
                    of: directory.path + "/", with: "")
                files.append(FileRecord(
                    path: "\(rootFolderName)/\(relative)",
                    url: fileURL,
                    modDate: values.contentModificationDate ?? Date()
                ))
            }
        }
        files.sort { $0.path < $1.path }
        return files
    }

    private static func fileSize(of url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes[.size] as? NSNumber)?.intValue ?? 0
    }

    /// 逐塊算檔案 CRC-32（不把整檔讀進記憶體）。
    static func crc32(contentsOf url: URL) throws -> UInt32 {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var state = crc32Seed
        while let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty {
            state = crc32Update(state, chunk)
        }
        return crc32Finalize(state)
    }

    private static func copyContents<S: ZipSink>(of url: URL, into sink: inout S) throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        while let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty {
            sink.write(chunk)
        }
    }

    // MARK: internals — 輸出端（ZipSink 協定在檔尾：Swift 不允許巢狀 protocol）

    private struct DataSink: ZipSink {
        var data = Data()
        var bytesWritten: Int { data.count }
        mutating func write(_ chunk: Data) { data.append(chunk) }
    }

    /// 寫檔失敗記在 `error`（第一個），之後的寫入全部略過；呼叫端在
    /// 每個條目後與收尾時檢查並拋出。
    private struct FileHandleSink: ZipSink {
        let handle: FileHandle
        private(set) var bytesWritten = 0
        private(set) var error: Error?

        init(handle: FileHandle) { self.handle = handle }

        mutating func write(_ chunk: Data) {
            guard error == nil else { return }
            do {
                try handle.write(contentsOf: chunk)
                bytesWritten += chunk.count
            } catch {
                self.error = error
            }
        }
    }

    /// local file header／central directory／EOCD 的組裝（兩種輸出端共用）。
    private struct ArchiveBuilder {
        private var centralDirectory = Data()
        private var entryCount = 0

        /// 寫入一個條目的 local file header；呼叫端接著把 `size` bytes 的
        /// 內容寫進 sink。
        mutating func beginEntry<S: ZipSink>(
            path: String, size: Int, crc: UInt32, modDate: Date, into sink: inout S
        ) throws {
            guard size <= Int(UInt32.max), sink.bytesWritten <= Int(UInt32.max) else {
                throw WriterError.tooLarge
            }
            guard entryCount < Int(UInt16.max) else { throw WriterError.tooManyEntries }
            let nameBytes = Data(path.utf8)
            let (dosTime, dosDate) = dosDateTime(from: modDate)
            let offset = UInt32(sink.bytesWritten)
            let size32 = UInt32(size)

            // Local file header
            var header = Data()
            header.appendLE(UInt32(0x04034b50))
            header.appendLE(UInt16(20))            // version needed: 2.0
            header.appendLE(UInt16(0x0800))        // flags: bit 11 = UTF-8 名稱
            header.appendLE(UInt16(0))             // method 0 = store
            header.appendLE(dosTime)
            header.appendLE(dosDate)
            header.appendLE(crc)
            header.appendLE(size32)                // compressed = raw
            header.appendLE(size32)
            header.appendLE(UInt16(nameBytes.count))
            header.appendLE(UInt16(0))             // extra len
            header.append(nameBytes)
            sink.write(header)

            // Central directory record（尾端統一輸出）
            centralDirectory.appendLE(UInt32(0x02014b50))
            centralDirectory.appendLE(UInt16(20))  // version made by
            centralDirectory.appendLE(UInt16(20))  // version needed
            centralDirectory.appendLE(UInt16(0x0800))
            centralDirectory.appendLE(UInt16(0))   // method 0
            centralDirectory.appendLE(dosTime)
            centralDirectory.appendLE(dosDate)
            centralDirectory.appendLE(crc)
            centralDirectory.appendLE(size32)
            centralDirectory.appendLE(size32)
            centralDirectory.appendLE(UInt16(nameBytes.count))
            centralDirectory.appendLE(UInt16(0))   // extra len
            centralDirectory.appendLE(UInt16(0))   // comment len
            centralDirectory.appendLE(UInt16(0))   // disk number start
            centralDirectory.appendLE(UInt16(0))   // internal attrs
            centralDirectory.appendLE(UInt32(0))   // external attrs
            centralDirectory.appendLE(offset)      // local header offset
            centralDirectory.append(nameBytes)
            entryCount += 1
        }

        /// 輸出 central directory ＋ EOCD。
        mutating func finish<S: ZipSink>(into sink: inout S) throws {
            guard sink.bytesWritten <= Int(UInt32.max) else { throw WriterError.tooLarge }
            let cdOffset = UInt32(sink.bytesWritten)
            sink.write(centralDirectory)

            var eocd = Data()
            eocd.appendLE(UInt32(0x06054b50))
            eocd.appendLE(UInt16(0))               // this disk
            eocd.appendLE(UInt16(0))               // cd start disk
            eocd.appendLE(UInt16(entryCount))
            eocd.appendLE(UInt16(entryCount))
            eocd.appendLE(UInt32(centralDirectory.count))
            eocd.appendLE(cdOffset)
            eocd.appendLE(UInt16(0))               // comment len
            sink.write(eocd)
        }
    }

    // MARK: internals — CRC / 時間

    /// CRC-32（IEEE 802.3，多項式 0xEDB88320）——zip 規格指定的校驗。
    /// Table-driven：音檔動輒數 MB，逐 bit 版本會拖慢匯出。
    private static let crcTable: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 {
            c = (c & 1 == 1) ? (0xEDB88320 ^ (c >> 1)) : (c >> 1)
        }
        return c
    }

    /// 串流 CRC 的起始狀態；每塊資料餵 `crc32Update`，最後 `crc32Finalize`。
    static let crc32Seed: UInt32 = 0xFFFFFFFF

    static func crc32Update(_ state: UInt32, _ data: Data) -> UInt32 {
        var crc = state
        data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            for byte in buffer {
                crc = crcTable[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
            }
        }
        return crc
    }

    static func crc32Finalize(_ state: UInt32) -> UInt32 {
        state ^ 0xFFFFFFFF
    }

    static func crc32(_ data: Data) -> UInt32 {
        crc32Finalize(crc32Update(crc32Seed, data))
    }

    /// MS-DOS 日期時間（zip header 格式；1980 年以前一律鉗到 1980）。
    static func dosDateTime(from date: Date) -> (time: UInt16, date: UInt16) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let c = calendar.dateComponents(
            [.year, .month, .day, .hour, .minute, .second], from: date)
        let year = max((c.year ?? 1980) - 1980, 0)
        let time = UInt16((c.hour ?? 0) << 11 | (c.minute ?? 0) << 5 | (c.second ?? 0) / 2)
        let dosDate = UInt16(year << 9 | (c.month ?? 1) << 5 | (c.day ?? 1))
        return (time, dosDate)
    }
}

/// StoreZipWriter 的位元組輸出端：記憶體（Data）或檔案（FileHandle）。
private protocol ZipSink {
    var bytesWritten: Int { get }
    mutating func write(_ data: Data)
}

private extension Data {
    mutating func appendLE(_ value: UInt16) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
    mutating func appendLE(_ value: UInt32) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
