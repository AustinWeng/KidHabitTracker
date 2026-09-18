// STUB — 合併時以對方版本為準
import Foundation

/// 國旗 emoji（U1 實作正式版）：ISO 3166-1 alpha-2 → regional indicator。
/// countryCode 空或不是兩個英文字母回 nil。
enum TravelFlag {
    static func emoji(countryCode: String) -> String? {
        let code = countryCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard code.count == 2, code.allSatisfy({ $0.isASCII && $0.isLetter }) else { return nil }
        var result = ""
        for scalar in code.unicodeScalars {
            guard let indicator = UnicodeScalar(0x1F1E6 + scalar.value - UnicodeScalar("A").value) else { return nil }
            result.unicodeScalars.append(indicator)
        }
        return result
    }
}
