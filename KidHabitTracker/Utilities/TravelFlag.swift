import Foundation

/// 1.15 旅行回憶：ISO 3166-1 alpha-2 國碼 → 國旗 emoji（兩個 regional indicator）。
/// 純函數；不依賴 UIKit，單元測試直測。
enum TravelFlag {
    /// "TW" → "🇹🇼"、"jp" → "🇯🇵"（大小寫不拘）。
    /// 空字串、長度不是 2、含非英文字母 → nil（UI 就不畫那面旗）。
    static func emoji(countryCode: String) -> String? {
        let code = countryCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard code.count == 2 else { return nil }
        var flag = ""
        for scalar in code.unicodeScalars {
            // "A"(65) … "Z"(90) → U+1F1E6 … U+1F1FF
            guard scalar.value >= 65, scalar.value <= 90,
                  let indicator = UnicodeScalar(0x1F1E6 + scalar.value - 65) else {
                return nil
            }
            flag.unicodeScalars.append(indicator)
        }
        return flag
    }
}
