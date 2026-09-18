import Foundation
import ImageIO
import CoreLocation

// MARK: - 旅行回憶：照片 EXIF 讀取（1.15）

/// 從使用者選的照片檔讀 GPS 座標與拍攝時間（純 ImageIO，不解碼像素）。
///
/// 隱私鐵則：只讀「使用者親手選進來」那張照片的 EXIF，不需要定位權限、
/// 不需要相簿權限（PhotosPicker 給的 Data 本身就帶 EXIF）。
///
/// 時間口徑（重要，UI／聚類都靠這個）：
/// * `takenAtLocal`＝EXIF `DateTimeOriginal` 的**字面**（拍攝當地的牆鐘時間），
///   用 UTC 時區的 DateFormatter 解析後原樣保存，**不做任何時區換算**——
///   沖繩下午三點拍的照片，拿回台灣看還是「下午三點」。
/// * `localDateString`＝同一字面的 "yyyy-MM-dd"，聚類用「同一當地日期」分組。
/// * `utcTimestamp`＝GPS DateStamp＋TimeStamp（GPS 衛星時間，永遠是 UTC）。
/// * `offsetMinutes`＝`OffsetTimeOriginal`（+09:00 → 540）；沒有就用
///   (takenAtLocal − utcTimestamp) 推，四捨五入到 15 分鐘吸收相機時鐘漂移。
///
/// Swift 6：CGImageSource 不是 Sendable，只在 `extract` 這一個 nonisolated
/// 靜態函數裡建立、使用、丟棄；回傳的 `Result` 只含值型別。
enum TravelPhotoMetadata {

    /// 讀出來的結果（全部值型別，Sendable）。
    struct Result: Sendable, Equatable {
        /// GPS 緯度（南半球為負）；nil＝照片沒 GPS。
        var latitude: Double?
        /// GPS 經度（西半球為負）；nil＝照片沒 GPS。
        var longitude: Double?
        /// 拍攝當地牆鐘時間（以 UTC 時區「字面」保存，不換算）。
        var takenAtLocal: Date?
        /// 拍攝當地日期 "yyyy-MM-dd"（聚類分組 key）。
        var localDateString: String?
        /// GPS 衛星時間（UTC）。
        var utcTimestamp: Date?
        /// 拍攝地相對 UTC 的分鐘偏移（台灣 480、日本 540、紐約夏令 −240）。
        var offsetMinutes: Int?

        var coordinate: CLLocationCoordinate2D? {
            guard let latitude, let longitude else { return nil }
            return CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        }

        var hasCoordinate: Bool { latitude != nil && longitude != nil }

        /// 沒座標也沒時間＝這張照片對旅行回憶沒有可用 metadata。
        var isEmpty: Bool {
            !hasCoordinate && takenAtLocal == nil && utcTimestamp == nil
        }
    }

    /// EXIF 日期字面格式（`yyyy:MM:dd HH:mm:ss`）。
    static let exifDateTimeFormat = "yyyy:MM:dd HH:mm:ss"

    /// 從照片檔 bytes 讀 metadata。
    ///
    /// 回 nil 的情況：不是 ImageIO 認得的圖、或圖裡**既沒 GPS 也沒任何拍攝時間**
    /// （例如經 `DiaryPhotoCompressor`／`UIImage.jpegData` 重新編碼過的照片——
    /// 那條路會把 EXIF 全部丟掉，所以要讀 metadata 一定要讀「原始」bytes）。
    /// 只缺 GPS 但有日期的照片回非 nil、`coordinate == nil`，UI 可讓使用者手動放地點。
    nonisolated static func extract(from data: Data) -> Result? {
        guard !data.isEmpty else { return nil }
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions),
              CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, sourceOptions) as? [String: Any]
        else { return nil }

        let gps = properties[kCGImagePropertyGPSDictionary as String] as? [String: Any]
        let exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any]
        let tiff = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any]

        var result = Result()

        // ---- GPS 座標（Ref 決定正負；值若已帶負號也照顧到） ----
        if let gps,
           let rawLat = doubleValue(gps[kCGImagePropertyGPSLatitude as String]),
           let rawLon = doubleValue(gps[kCGImagePropertyGPSLongitude as String]) {
            let latRef = (gps[kCGImagePropertyGPSLatitudeRef as String] as? String)?.uppercased()
            let lonRef = (gps[kCGImagePropertyGPSLongitudeRef as String] as? String)?.uppercased()
            let lat = signed(rawLat, ref: latRef, negativeRef: "S", positiveRef: "N")
            let lon = signed(rawLon, ref: lonRef, negativeRef: "W", positiveRef: "E")
            if (-90...90).contains(lat), (-180...180).contains(lon), !(lat == 0 && lon == 0) {
                result.latitude = lat
                result.longitude = lon
            }
        }

        // ---- 拍攝當地時間字面（DateTimeOriginal → TIFF DateTime 備援） ----
        let localLiteral = (exif?[kCGImagePropertyExifDateTimeOriginal as String] as? String)
            ?? (exif?[kCGImagePropertyExifDateTimeDigitized as String] as? String)
            ?? (tiff?[kCGImagePropertyTIFFDateTime as String] as? String)
        if let localLiteral, let local = parseExifWallClock(localLiteral) {
            result.takenAtLocal = local
            result.localDateString = localDateString(from: local)
        }

        // ---- GPS 衛星時間（UTC） ----
        if let gps,
           let dateStamp = gps[kCGImagePropertyGPSDateStamp as String] as? String,
           let timeStamp = gps[kCGImagePropertyGPSTimeStamp as String] as? String {
            result.utcTimestamp = parseGPSTimestamp(dateStamp: dateStamp, timeStamp: timeStamp)
        }

        // ---- 時區偏移：OffsetTimeOriginal 優先，否則用兩個時間相減推 ----
        if let offsetLiteral = exif?[kCGImagePropertyExifOffsetTimeOriginal as String] as? String,
           let minutes = parseOffsetMinutes(offsetLiteral) {
            result.offsetMinutes = minutes
        } else if let local = result.takenAtLocal, let utc = result.utcTimestamp {
            result.offsetMinutes = inferOffsetMinutes(local: local, utc: utc)
        }

        return result.isEmpty ? nil : result
    }

    // MARK: - 解析小工具（純函數，測試可直測）

    /// "yyyy:MM:dd HH:mm:ss" 字面 → 以 UTC 當牆鐘保存的 Date。
    nonisolated static func parseExifWallClock(_ literal: String) -> Date? {
        let trimmed = literal.trimmingCharacters(in: .whitespaces)
        // 有些相機寫 "    :  :     :  :  "（空值），DateFormatter 會擋掉。
        guard trimmed.count >= exifDateTimeFormat.count else { return nil }
        let formatter = makeUTCFormatter(exifDateTimeFormat)
        return formatter.date(from: String(trimmed.prefix(exifDateTimeFormat.count)))
    }

    /// GPS DateStamp "yyyy:MM:dd"＋TimeStamp "HH:mm:ss(.SS)" → UTC Date。
    nonisolated static func parseGPSTimestamp(dateStamp: String, timeStamp: String) -> Date? {
        // TimeStamp 可能帶小數秒（"03:15:00.00"），只取整數秒。
        let parts = timeStamp.split(separator: ":").map { String($0) }
        guard parts.count == 3 else { return nil }
        let hh = parts[0], mm = parts[1]
        let ss = parts[2].split(separator: ".").first.map(String.init) ?? parts[2]
        let literal = "\(dateStamp.trimmingCharacters(in: .whitespaces)) \(hh):\(mm):\(ss)"
        return makeUTCFormatter(exifDateTimeFormat).date(from: literal)
    }

    /// "+09:00" → 540、"-05:30" → −330、"Z" → 0；格式不對回 nil。
    nonisolated static func parseOffsetMinutes(_ literal: String) -> Int? {
        let s = literal.trimmingCharacters(in: .whitespaces)
        if s == "Z" { return 0 }
        guard let signChar = s.first, signChar == "+" || signChar == "-" else { return nil }
        let body = s.dropFirst()
        let comps = body.split(separator: ":")
        guard comps.count == 2, let h = Int(comps[0]), let m = Int(comps[1]),
              (0...23).contains(h), (0...59).contains(m) else { return nil }
        let total = h * 60 + m
        return signChar == "-" ? -total : total
    }

    /// (當地牆鐘 − UTC) 推時區，四捨五入到 15 分鐘（所有時區都是 15 分鐘倍數），
    /// 超出 ±14 小時視為資料異常回 nil。
    nonisolated static func inferOffsetMinutes(local: Date, utc: Date) -> Int? {
        let minutes = local.timeIntervalSince(utc) / 60
        let rounded = Int((minutes / 15).rounded()) * 15
        guard abs(rounded) <= 14 * 60 else { return nil }
        return rounded
    }

    /// 以 UTC 字面取 "yyyy-MM-dd"。
    nonisolated static func localDateString(from wallClock: Date) -> String {
        makeUTCFormatter("yyyy-MM-dd").string(from: wallClock)
    }

    // MARK: - private

    private nonisolated static func makeUTCFormatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = format
        return formatter
    }

    private nonisolated static func doubleValue(_ any: Any?) -> Double? {
        switch any {
        case let d as Double: return d.isFinite ? d : nil
        case let n as NSNumber: return n.doubleValue.isFinite ? n.doubleValue : nil
        case let s as String: return Double(s)
        default: return nil
        }
    }

    /// Ref 為負向字母（S／W）→ 取負；正向（N／E）→ 取正；沒 Ref → 保留原值正負。
    private nonisolated static func signed(_ value: Double, ref: String?, negativeRef: String, positiveRef: String) -> Double {
        switch ref {
        case negativeRef: return -abs(value)
        case positiveRef: return abs(value)
        default: return value
        }
    }
}
