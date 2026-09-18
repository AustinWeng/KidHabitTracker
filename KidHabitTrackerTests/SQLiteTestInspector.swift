import Foundation
import SQLite3

/// 測試輔助：不經 SwiftData 直接讀 SQLite 檔，確認資料真的落在哪個 store、哪張表。
/// Core Data 的連線可能還在關閉／checkpoint（WAL 上鎖），所以 open 與 prepare 遇到
/// BUSY／LOCKED 都會短暫重試，並設 busy timeout——這是測試輔助的穩定性，不是被測邏輯。
/// TravelStoreSplitTests 與 LegacyTravelMigrationTests 共用。
enum SQLiteTestInspector {

    struct ReadError: Error, CustomStringConvertible {
        let stage: String
        let code: Int32
        let file: String
        var description: String { "SQLite \(stage) 失敗 code=\(code)：\(file)" }
    }

    /// 開檔＋執行一段查詢；open／prepare 對 BUSY／LOCKED 重試。
    private static func withStatement<T>(
        _ sql: String, in url: URL, _ body: (OpaquePointer) throws -> T
    ) throws -> T {
        var db: OpaquePointer?
        var openCode: Int32 = SQLITE_OK
        for _ in 0..<40 {
            openCode = sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE, nil)
            if openCode == SQLITE_OK, db != nil { break }
            if db != nil { sqlite3_close(db); db = nil }
            Thread.sleep(forTimeInterval: 0.05)
        }
        guard openCode == SQLITE_OK, let db else {
            throw ReadError(stage: "open", code: openCode, file: url.lastPathComponent)
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 3_000)

        var statement: OpaquePointer?
        var prepareCode: Int32 = SQLITE_OK
        for _ in 0..<40 {
            prepareCode = sqlite3_prepare_v2(db, sql, -1, &statement, nil)
            if prepareCode == SQLITE_OK { break }
            if statement != nil { sqlite3_finalize(statement); statement = nil }
            guard prepareCode == SQLITE_BUSY || prepareCode == SQLITE_LOCKED else { break }
            Thread.sleep(forTimeInterval: 0.05)
        }
        guard prepareCode == SQLITE_OK, let statement else {
            throw ReadError(stage: "prepare(\(sql))", code: prepareCode, file: url.lastPathComponent)
        }
        defer { sqlite3_finalize(statement) }
        return try body(statement)
    }

    /// 執行單欄查詢、回傳每列第一欄的字串。
    static func firstColumn(_ sql: String, in url: URL) throws -> [String] {
        try withStatement(sql, in: url) { statement in
            var values: [String] = []
            while true {
                let step = sqlite3_step(statement)
                if step == SQLITE_ROW {
                    if let cString = sqlite3_column_text(statement, 0) {
                        values.append(String(cString: cString))
                    }
                    continue
                }
                guard step == SQLITE_DONE else {
                    throw ReadError(stage: "step(\(sql))", code: step, file: url.lastPathComponent)
                }
                break
            }
            return values
        }
    }

    /// 資料表名稱集合。
    static func tableNames(in url: URL) throws -> Set<String> {
        Set(try firstColumn("SELECT name FROM sqlite_master WHERE type = 'table'", in: url))
    }

    /// 資料表列數（表不存在回 nil）。
    static func rowCount(_ table: String, in url: URL) throws -> Int? {
        guard try tableNames(in: url).contains(table) else { return nil }
        return try firstColumn("SELECT count(*) FROM \(table)", in: url).first.flatMap(Int.init)
    }

    /// 資料表欄位名稱集合。
    static func columnNames(_ table: String, in url: URL) throws -> Set<String> {
        Set(try firstColumn("SELECT name FROM pragma_table_info('\(table)')", in: url))
    }

    /// ZTRAVELPHOTO 的 ZID（16 bytes uuid_t）→ 照片 bytes。只對 **inline** blob 有意義：
    /// 走 externalStorage 的列 ZIMAGEDATA 存的是外部檔參照，不是照片 bytes。
    /// Core Data 對 `allowsExternalBinaryDataStorage` 的欄位 inline 存放時，blob 前面多
    /// 1 個 byte 的標記（實測 0x01，後面才是 FFD8 開頭的 JPEG）——這裡剝掉它，回傳
    /// 的才是 SwiftData 讀到的 `imageData`。
    static func inlinePhotoBlobs(in url: URL) throws -> [UUID: Data] {
        try withStatement("SELECT ZID, ZIMAGEDATA FROM ZTRAVELPHOTO", in: url) { statement in
            var blobs: [UUID: Data] = [:]
            while true {
                let step = sqlite3_step(statement)
                if step == SQLITE_ROW {
                    guard sqlite3_column_bytes(statement, 0) == 16,
                          let idBytes = sqlite3_column_blob(statement, 0) else { continue }
                    let id = UUID(uuid: idBytes.load(as: uuid_t.self))
                    let length = Int(sqlite3_column_bytes(statement, 1))
                    if length > 1, let dataBytes = sqlite3_column_blob(statement, 1) {
                        blobs[id] = Data(bytes: dataBytes, count: length).dropFirst()
                    } else {
                        blobs[id] = Data()
                    }
                    continue
                }
                guard step == SQLITE_DONE else {
                    throw ReadError(stage: "step(photoBlobs)", code: step, file: url.lastPathComponent)
                }
                break
            }
            return blobs
        }
    }
}
