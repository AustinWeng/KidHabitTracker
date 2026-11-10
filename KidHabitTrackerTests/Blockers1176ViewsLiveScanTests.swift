import XCTest

/// 1.17.6 橫向主題 1：「拿第一個符合的列／第一個家庭」「從全部 profiles 直接篩小孩」這種寫法，
/// 一律改走既有 helper（`liveRow`、`liveChildren`、`families.primary`）。掃 `KidHabitTracker/Views`、
/// `KidHabitTracker/Services`、`KidHabitTracker/App` 全部 .swift；刻意留下的地方必須列在下面的豁免清單
/// （檔名＋那一行的片段＋理由），不用寬鬆規則放行。
final class Blockers1176ViewsLiveScanTests: XCTestCase {

    private struct Exemption {
        let file: String
        let fragment: String
        let reason: String
    }

    /// 同型寫法、但刻意不改的地方。
    private let exemptions: [Exemption] = [
        Exemption(file: "Views/Parent/RecentDeletionsView.swift",
                  fragment: "localChildIds: Set(allProfiles.filter { $0.role == .child }",
                  reason: "只取 id 集合判斷「這台還有沒有這個小孩」，孤兒同 id 不影響結果（C 分區報告）"),
        Exemption(file: "Views/Parent/SettingsView.swift",
                  fragment: "let localChildIDs = Set(allProfiles.filter { $0.role == .child }",
                  reason: "重新連結時比對是不是同一個家庭，只用 id 集合（WP1 守門），改成 liveChildren 不改結果但也不需要"),
        Exemption(file: "Views/Parent/SettingsView.swift",
                  fragment: "// 1.17.6 豁免：獎勵設定副作用逐列處理",
                  reason: "rewardChildren：獎勵設定開關的副作用（退／補今天全勤）逐列處理；收斂同 id 會漏掉另一列，屬行為改變，留待設計"),
        Exemption(file: "Services/DuplicateFamilyMerge.swift",
                  fragment: "families.first(where: { $0.persistentModelID == entry.model })",
                  reason: "禁區（另一條線）；以 persistentModelID 找同一列，不是「第一個家庭」"),
        Exemption(file: "Services/FamilyCloud/StarEventRecorder.swift",
                  fragment: "profiles.first(where: { $0.id == delta.child && $0.role == .child })",
                  reason: "禁區（另一條線）；同型寫法，回報給指揮官，這條線不改"),
        Exemption(file: "App/KidHabitTrackerApp.swift",
                  fragment: "ProfilePickerView(family: families.primary ?? families[0])",
                  reason: "有 Family 時 primary 一定不是 nil，[0] 是不可達的型別退路"),
    ]

    /// 同型寫法的規則（只求「現在的漏網處會紅、修完會綠」）。
    private let patterns: [NSRegularExpression] = [
        #"\b(allProfiles|profiles)\.first ?(\(where: ?)?\{ ?\$0\.id =="#,
        #"\ballProfiles\.filter ?\{ ?\$0\.role == \.child(?! \}\.liveRow\()"#,
        #"\bfamilies\.first\b"#,
        #"\bfamilies\[0\]"#,
    ].map { try! NSRegularExpression(pattern: $0) }

    private var appRoot: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("KidHabitTracker")
    }

    private struct Hit: CustomStringConvertible {
        let file: String
        let line: Int
        let text: String
        var description: String { "\(file):\(line)  \(text)" }
    }

    private func scan() throws -> (hits: [Hit], filesScanned: Int) {
        var hits: [Hit] = []
        var files = 0
        for dir in ["Views", "Services", "App"] {
            let base = appRoot.appendingPathComponent(dir)
            guard let walker = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil) else {
                throw XCTSkip("讀不到原始碼目錄 \(dir)")
            }
            for case let url as URL in walker where url.pathExtension == "swift" {
                guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
                files += 1
                let relative = String(url.path.dropFirst(appRoot.path.count + 1))
                for (index, line) in text.components(separatedBy: "\n").enumerated() {
                    let trimmed = line.trimmingCharacters(in: .whitespaces)
                    if trimmed.hasPrefix("//") { continue }
                    let range = NSRange(line.startIndex..., in: line)
                    if patterns.contains(where: { $0.firstMatch(in: line, range: range) != nil }) {
                        hits.append(Hit(file: relative, line: index + 1, text: trimmed))
                    }
                }
            }
        }
        return (hits, files)
    }

    func testNoFirstRowOrUnscopedChildListOutsideExemptions() throws {
        let (hits, files) = try scan()
        XCTAssertGreaterThan(files, 50, "真的掃到檔案（不是空目錄）")
        let unexempted = hits.filter { hit in
            !exemptions.contains { $0.file == hit.file && hit.text.contains($0.fragment) }
        }
        XCTAssertTrue(unexempted.isEmpty,
                      "改走 liveRow／liveChildren／families.primary，或列進豁免清單：\n"
                        + unexempted.map(\.description).joined(separator: "\n"))
        // 豁免清單不能過期：每一條都還對得到一處。
        for exemption in exemptions {
            XCTAssertTrue(hits.contains { $0.file == exemption.file && $0.text.contains(exemption.fragment) },
                          "豁免已對不到程式碼，請刪掉：\(exemption.file)  \(exemption.fragment)")
        }
    }

    /// 選人頁的小孩卡與「有小孩被隱藏」的比較用同一個口徑（liveChildren），重複資料時不會誤顯示提示。
    func testProfilePickerUsesLiveChildrenForBothCounts() throws {
        let url = appRoot.appendingPathComponent("Views/Launch/ProfilePickerView.swift")
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { throw XCTSkip("讀不到 ProfilePickerView") }
        XCTAssertFalse(text.contains("(family.profiles ?? []).filter { $0.role == .child }"),
                       "選人頁不再直接篩 family.profiles 的小孩")
        XCTAssertGreaterThanOrEqual(text.components(separatedBy: "(family.profiles ?? []).liveChildren").count - 1, 2,
                                    "小孩卡與隱藏比較都用 liveChildren")
    }
}
