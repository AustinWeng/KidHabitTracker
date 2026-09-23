import XCTest
import UIKit
@testable import KidHabitTracker

/// 1.17：使用者資料裡的 SF Symbol 名稱（`StoredSymbol`）與 App 內建的圖示目錄。
///
/// 起因：預設獎勵「遊樂園一日遊」存的是 `ferriswheel`，iOS 26.4／26.5／27.0 的符號目錄都沒有
/// 這個名稱；小孩端 `RewardShopView` 直接 `Image(systemName:)`，卡片上只剩空白圓（1.16 上架版
/// 截圖就是空的）。家長端 `DoodleIconBadge` 原本就會退回 sparkles。
@MainActor
final class StoredSymbolTests: XCTestCase {

    /// 部署目標（project.yml `deploymentTarget.iOS`）。
    private let deploymentTarget = (17, 0)

    /// 這台模擬器畫不出來的名稱。
    private func unrenderable(_ names: [String]) -> [String] {
        names.filter { UIImage(systemName: $0) == nil }
    }

    /// App 內建、會存進資料或直接拿來畫的所有圖示名稱。
    private var catalogSymbols: [(source: String, name: String)] {
        var all: [(String, String)] = []
        all += DataSeeder.defaultRewards.map { ("DataSeeder.defaultRewards", $0.icon) }
        all += DataSeeder.defaultTemplates.map { ("DataSeeder.defaultTemplates", $0.icon) }
        all += DataSeeder.childAvatars.map { ("DataSeeder.childAvatars", $0) }
        all += rewardIconOptions.map { ("rewardIconOptions", $0) }
        all += TaskTemplateEditView.iconOptions.map { ("TaskTemplateEditView.iconOptions", $0) }
        all += LevelDefinition.defaults.map { ("LevelDefinition.defaults", $0.icon) }
        all += BadgeDefinition.all.map { ("BadgeDefinition.all", $0.iconName) }
        all += TaskCategory.allCases.map { ("TaskCategory", $0.iconName) }
        all += ChildAvatarCatalog.options.map { ("ChildAvatarCatalog.options", $0) }
        all += StoredSymbol.legacyReplacements.values.map { ("StoredSymbol.legacyReplacements", $0) }
        all.append(("StoredSymbol.fallback", StoredSymbol.fallback))
        return all
    }

    // MARK: - 替換表與備用圖示

    func testKnownDeadNamesMapToTicket() {
        XCTAssertEqual(StoredSymbol.canonical("ferriswheel"), "ticket.fill")
        XCTAssertEqual(StoredSymbol.canonical("ferriswheel.fill"), "ticket.fill")
        // 其他名稱原樣通過（包含找不到的，替換表不查系統目錄）。
        XCTAssertEqual(StoredSymbol.canonical("gift.fill"), "gift.fill")
        XCTAssertEqual(StoredSymbol.canonical("dd.no.such.symbol"), "dd.no.such.symbol")
    }

    /// 負向對照：舊名稱在這台模擬器上真的畫不出來（這就是空白圓的原因），替代符號畫得出來。
    func testOldNameIsGoneAndReplacementRenders() {
        XCTAssertNil(UIImage(systemName: "ferriswheel"),
                     "ferriswheel 在 iOS 26.4–27.0 的符號目錄都沒有；若新 runtime 又有了，替換仍無害")
        XCTAssertNil(UIImage(systemName: "ferriswheel.fill"))
        XCTAssertNotNil(UIImage(systemName: "ticket.fill"))
        XCTAssertNotNil(UIImage(systemName: StoredSymbol.fallback))
    }

    func testDisplayNameNeverReturnsAnUnrenderableName() {
        XCTAssertEqual(StoredSymbol.displayName("ferriswheel"), "ticket.fill")
        XCTAssertEqual(StoredSymbol.displayName("ferriswheel.fill"), "ticket.fill")
        XCTAssertEqual(StoredSymbol.displayName("gift.fill"), "gift.fill")
        // 其他找不到的名稱（例如新版 App 寫入、這版 iOS 沒有的符號）→ 家長端原本的備用圖示。
        XCTAssertEqual(StoredSymbol.displayName("dd.no.such.symbol"), "sparkles")
        XCTAssertEqual(StoredSymbol.displayName(""), "sparkles")
        for name in ["ferriswheel", "dd.no.such.symbol", "", "star.fill"] {
            XCTAssertNotNil(UIImage(systemName: StoredSymbol.displayName(name)), name)
        }
    }

    // MARK: - 內建目錄

    /// 內建目錄裡每個名稱都要在這台模擬器上畫得出來。負向對照：同一個檢查會抓出 `ferriswheel`。
    func testEveryBuiltInSymbolRendersOnThisRuntime() {
        XCTAssertEqual(unrenderable(["ferriswheel", "gift.fill"]), ["ferriswheel"], "檢查本身要能抓到失效名稱")
        let missing = catalogSymbols.filter { UIImage(systemName: $0.name) == nil }
        XCTAssertTrue(missing.isEmpty, "畫不出來：\(missing)")
    }

    /// 預設獎勵「遊樂園一日遊」改存 `ticket.fill`，新增／編輯獎勵的圖示格也換掉舊名稱。
    func testThemeParkRewardUsesTicket() {
        let themePark = DataSeeder.defaultRewards.first { $0.key == "theme_park_day" }
        XCTAssertEqual(themePark?.icon, "ticket.fill")
        XCTAssertTrue(rewardIconOptions.contains("ticket.fill"))
        XCTAssertFalse(rewardIconOptions.contains("ferriswheel"))
        XCTAssertEqual(Set(rewardIconOptions).count, rewardIconOptions.count, "圖示格不能有重複")
    }

    /// 內建目錄的名稱要從部署目標 iOS 17.0 起每一版都有：讀這個模擬器 runtime 的
    /// CoreGlyphs `name_availability.plist`（每個名稱首次出現的版本）。實機沒有這個路徑就略過。
    func testEveryBuiltInSymbolExistsSinceDeploymentTarget() throws {
        guard let root = ProcessInfo.processInfo.environment["IPHONE_SIMULATOR_ROOT"] else {
            throw XCTSkip("不在模擬器上，讀不到 runtime 的符號目錄")
        }
        let candidates = [
            "\(root)/System/Library/CoreServices/CoreGlyphs.bundle/name_availability.plist",
            "\(root)/System/Library/PrivateFrameworks/SFSymbols.framework/CoreGlyphs.bundle/name_availability.plist",
        ]
        guard let path = candidates.first(where: { FileManager.default.fileExists(atPath: $0) }),
              let data = FileManager.default.contents(atPath: path),
              let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let symbols = plist["symbols"] as? [String: String],
              let releases = plist["year_to_release"] as? [String: [String: String]]
        else {
            throw XCTSkip("這個 runtime 沒有 name_availability.plist")
        }

        func introducedIOS(_ name: String) -> (Int, Int)? {
            guard let year = symbols[name], let ios = releases[year]?["iOS"] else { return nil }
            let parts = ios.split(separator: ".").compactMap { Int($0) }
            return (parts.first ?? 99, parts.count > 1 ? parts[1] : 0)
        }

        // 負向對照：舊名稱在目錄裡查不到；替代符號是 iOS 14 起就有。
        XCTAssertNil(introducedIOS("ferriswheel"))
        let ticket = try XCTUnwrap(introducedIOS("ticket.fill"))
        XCTAssertTrue(ticket <= deploymentTarget, "ticket.fill 從 iOS \(ticket) 起才有")

        var problems: [String] = []
        for (source, name) in catalogSymbols {
            guard let version = introducedIOS(name) else {
                problems.append("\(source)：\(name) 不在符號目錄")
                continue
            }
            if version > deploymentTarget {
                problems.append("\(source)：\(name) 從 iOS \(version.0).\(version.1) 起才有")
            }
        }
        XCTAssertTrue(problems.isEmpty, problems.joined(separator: "\n"))
    }
}
