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
// 壓縮格式，再 deflate 一次只浪費電；store-only 讓 writer 縮到 ~120 行、
// 零依賴，產物任何解壓工具（含 iOS 檔案 App、macOS 雙擊）都認得。
//
// 同步範圍鐵則不變：這裡只「讀」DiaryEntry 落檔，SnapshotSchema／
// SnapshotMergeService 零接觸。

// MARK: - Sendable payload

/// 匯出用的日記快照（plain struct）。@Model 不可跨 actor，所以在 MainActor
/// 先把要落檔的欄位抽成 Sendable payload，重活（落檔＋壓 zip）丟背景。
struct DiaryExportItem: Sendable {
    let id: UUID
    let date: Date
    let text: String
    /// 心情 raw string（"happy"…；"" = 沒選）。
    let mood: String
    let audioDuration: Double
    let audioData: Data?
    let photos: [Data]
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

    var errorDescription: String? {
        switch self {
        case .noEntries:
            return String(localized: "沒有可匯出的日記。")
        }
    }
}

// MARK: - Service

enum DiaryExportService {

    /// MainActor 側：把小孩的全部日記抽成 Sendable payload，舊→新排序。
    @MainActor
    static func makeItems(for child: UserProfile) -> [DiaryExportItem] {
        let entries = (child.diaryEntries ?? [])
            .sorted { $0.createdAt < $1.createdAt }
        return entries.map { entry in
            DiaryExportItem(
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

    /// 產出備份 zip，回傳 zip URL（在 tmp 下的獨立資料夾，分享完系統回收）。
    /// 可在任意 executor 上跑（payload 已 Sendable）；`progress(done, total)`
    /// 每落完一篇日記的檔案回呼一次。
    static func export(
        childName: String,
        items: [DiaryExportItem],
        now: Date = Date(),
        progress: (@Sendable (Int, Int) -> Void)? = nil
    ) throws -> URL {
        guard !items.isEmpty else { throw DiaryExportError.noEntries }

        let folderName = exportFolderName(childName: childName, date: now)
        let workRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("DiaryExport-\(UUID().uuidString)", isDirectory: true)
        let stagingDir = workRoot.appendingPathComponent(folderName, isDirectory: true)
        let mediaDir = stagingDir.appendingPathComponent("media", isDirectory: true)
        try FileManager.default.createDirectory(at: mediaDir, withIntermediateDirectories: true)

        // 1) media 落檔（001 起、舊→新），同步記下每篇的相對路徑。
        var mediaFiles: [(item: DiaryExportItem, audio: String?, photos: [String])] = []
        for (index, item) in items.enumerated() {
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
            mediaFiles.append((item, audioPath, photoPaths))
            progress?(index + 1, items.count)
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

        // 4) 打包 zip（staging 目錄遞迴收檔 → store-only writer）。
        let zipURL = workRoot.appendingPathComponent("\(folderName).zip")
        let zipData = try StoreZipWriter.archive(directory: stagingDir, rootFolderName: folderName)
        try zipData.write(to: zipURL)

        // staging 檔案已進 zip，原地清掉省一份空間（zip 留著給分享）。
        try? FileManager.default.removeItem(at: stagingDir)
        return zipURL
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
/// 單檔 4GB／65535 個條目的 zip64 門檻遠超日記備份的量級，不處理。
enum StoreZipWriter {

    struct Entry {
        /// zip 內相對路徑（"folder/media/001.m4a"），一律 "/" 分隔。
        let path: String
        let data: Data
        let modDate: Date
    }

    /// 遞迴收整個資料夾（檔案按路徑排序，產物 deterministic），
    /// zip 內路徑以 `rootFolderName/` 開頭。
    static func archive(directory: URL, rootFolderName: String) throws -> Data {
        var entries: [Entry] = []
        let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey]
        if let enumerator = FileManager.default.enumerator(
            at: directory, includingPropertiesForKeys: keys) {
            for case let fileURL as URL in enumerator {
                let values = try fileURL.resourceValues(forKeys: Set(keys))
                guard values.isRegularFile == true else { continue }
                let relative = fileURL.path.replacingOccurrences(
                    of: directory.path + "/", with: "")
                entries.append(Entry(
                    path: "\(rootFolderName)/\(relative)",
                    data: try Data(contentsOf: fileURL),
                    modDate: values.contentModificationDate ?? Date()
                ))
            }
        }
        entries.sort { $0.path < $1.path }
        return archive(entries: entries)
    }

    static func archive(entries: [Entry]) -> Data {
        var output = Data()
        var centralDirectory = Data()

        for entry in entries {
            let nameBytes = Data(entry.path.utf8)
            let crc = crc32(entry.data)
            let (dosTime, dosDate) = dosDateTime(from: entry.modDate)
            let offset = UInt32(output.count)

            // Local file header
            output.appendLE(UInt32(0x04034b50))
            output.appendLE(UInt16(20))            // version needed: 2.0
            output.appendLE(UInt16(0x0800))        // flags: bit 11 = UTF-8 名稱
            output.appendLE(UInt16(0))             // method 0 = store
            output.appendLE(dosTime)
            output.appendLE(dosDate)
            output.appendLE(crc)
            output.appendLE(UInt32(entry.data.count))   // compressed = raw
            output.appendLE(UInt32(entry.data.count))
            output.appendLE(UInt16(nameBytes.count))
            output.appendLE(UInt16(0))             // extra len
            output.append(nameBytes)
            output.append(entry.data)

            // Central directory record（尾端統一輸出）
            centralDirectory.appendLE(UInt32(0x02014b50))
            centralDirectory.appendLE(UInt16(20))  // version made by
            centralDirectory.appendLE(UInt16(20))  // version needed
            centralDirectory.appendLE(UInt16(0x0800))
            centralDirectory.appendLE(UInt16(0))   // method 0
            centralDirectory.appendLE(dosTime)
            centralDirectory.appendLE(dosDate)
            centralDirectory.appendLE(crc)
            centralDirectory.appendLE(UInt32(entry.data.count))
            centralDirectory.appendLE(UInt32(entry.data.count))
            centralDirectory.appendLE(UInt16(nameBytes.count))
            centralDirectory.appendLE(UInt16(0))   // extra len
            centralDirectory.appendLE(UInt16(0))   // comment len
            centralDirectory.appendLE(UInt16(0))   // disk number start
            centralDirectory.appendLE(UInt16(0))   // internal attrs
            centralDirectory.appendLE(UInt32(0))   // external attrs
            centralDirectory.appendLE(offset)      // local header offset
            centralDirectory.append(nameBytes)
        }

        let cdOffset = UInt32(output.count)
        output.append(centralDirectory)

        // End of central directory
        output.appendLE(UInt32(0x06054b50))
        output.appendLE(UInt16(0))                 // this disk
        output.appendLE(UInt16(0))                 // cd start disk
        output.appendLE(UInt16(entries.count))
        output.appendLE(UInt16(entries.count))
        output.appendLE(UInt32(centralDirectory.count))
        output.appendLE(cdOffset)
        output.appendLE(UInt16(0))                 // comment len
        return output
    }

    // MARK: internals

    /// CRC-32（IEEE 802.3，多項式 0xEDB88320）——zip 規格指定的校驗。
    /// Table-driven：音檔動輒數 MB，逐 bit 版本會拖慢匯出。
    private static let crcTable: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 {
            c = (c & 1 == 1) ? (0xEDB88320 ^ (c >> 1)) : (c >> 1)
        }
        return c
    }

    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            for byte in buffer {
                crc = crcTable[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
            }
        }
        return crc ^ 0xFFFFFFFF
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

private extension Data {
    mutating func appendLE(_ value: UInt16) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
    mutating func appendLE(_ value: UInt32) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
