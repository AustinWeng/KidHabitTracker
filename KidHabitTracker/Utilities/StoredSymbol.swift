import SwiftUI
import UIKit

/// 1.17：顯示「存在使用者資料裡」的 SF Symbol 名稱——獎勵、任務範本、兌換紀錄、
/// 小孩大頭貼、等級圖示。
///
/// 系統的符號目錄會隨 iOS 改版增刪。1.16 以前預設獎勵「遊樂園一日遊」存的是
/// `ferriswheel`，iOS 26.4／26.5／27.0 模擬器的符號目錄都已經沒有這個名稱；
/// `Image(systemName:)` 找不到名稱時什麼都不畫，小孩的獎勵卡上只剩一個空白圓。
///
/// 使用者已存的名稱一律不改（同步、備份、舊版 App 都還會讀到原字串），只在顯示時換：
/// 1. 已知失效的名稱 → 固定的替代符號（`legacyReplacements`），每台裝置都畫同一個；
/// 2. 其他這台裝置找不到的名稱（例如新版 App 寫入、舊版 iOS 沒有的符號）→ `fallback`，
///    也就是家長端 `DoodleIconBadge` 原本就在用的備用圖示。
enum StoredSymbol {
    /// 已知失效的名稱 → 替代符號。替代符號必須從部署目標 iOS 17.0 起每一版都有：
    /// `ticket.fill` 是 iOS 14 起就有的符號（遊樂園的門票）。
    static let legacyReplacements: [String: String] = [
        "ferriswheel": "ticket.fill",
        // DESIGN.md 記載更早的版本存的是 `ferriswheel.fill`，同樣已不在符號目錄裡。
        "ferriswheel.fill": "ticket.fill",
    ]

    /// 這台裝置找不到名稱時的備用圖示（家長端 `DoodleIconBadge` 1.16 起就用這個）。
    static let fallback = "sparkles"

    /// 只套用已知的替換表，不查系統目錄（純函數）。
    static func canonical(_ name: String) -> String {
        legacyReplacements[name] ?? name
    }

    /// 真正拿去畫的名稱：先套替換表；這台裝置的符號目錄仍找不到，就改用備用圖示。
    static func displayName(_ name: String) -> String {
        let name = canonical(name)
        return UIImage(systemName: name) == nil ? fallback : name
    }
}

extension Image {
    /// 畫使用者資料裡的 SF Symbol 名稱（見 `StoredSymbol`）：已知失效的名稱換成替代符號，
    /// 其他找不到的名稱畫備用圖示，不會畫出空白。
    init(storedSymbol name: String) {
        self.init(systemName: StoredSymbol.displayName(name))
    }
}
