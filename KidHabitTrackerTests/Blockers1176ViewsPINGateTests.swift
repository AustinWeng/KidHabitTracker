import XCTest

/// 1.17.6 D-P1-1：刪除／清除前的 PIN 確認要走持久化的鎖定（`PINLockoutPolicy` 的共用 key）與
/// `ParentPINCandidates`，不能用自己的記憶體計數（關掉 sheet 重開就歸零＝可以無限次猜）。
final class Blockers1176ViewsPINGateTests: XCTestCase {

    private var appRoot: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("KidHabitTracker")
    }

    private func source(_ relative: String) throws -> String {
        guard let text = try? String(contentsOf: appRoot.appendingPathComponent(relative), encoding: .utf8) else {
            throw XCTSkip("讀不到原始碼 \(relative)")
        }
        return text
    }

    /// 比對家長 PIN、但刻意不走鎖定的 View（名字＋理由）。
    private let exemptions: [String: String] = [
        "ChangePINView": "變更 PIN 時先驗目前的 PIN；只在已通過 PIN 的家長模式內可達，1.17.6 不改（回報列出）",
    ]

    /// 檔案裡每個 `struct X` 的範圍（到下一個頂層 struct 為止）。
    private func structs(in text: String) -> [(name: String, body: String)] {
        let regex = try! NSRegularExpression(pattern: #"(?m)^(?:private |fileprivate )?struct (\w+)"#)
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        return matches.enumerated().map { index, match in
            let end = index + 1 < matches.count ? matches[index + 1].range.location : ns.length
            let body = ns.substring(with: NSRange(location: match.range.location, length: end - match.range.location))
            return (ns.substring(with: match.range(at: 1)), body)
        }
    }

    func testEveryParentPINComparisonUsesTheSharedLockout() throws {
        guard let walker = FileManager.default.enumerator(at: appRoot.appendingPathComponent("Views"),
                                                          includingPropertiesForKeys: nil) else {
            throw XCTSkip("讀不到 Views")
        }
        var gates: [String] = []
        for case let url as URL in walker where url.pathExtension == "swift" {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            for (name, body) in structs(in: text)
            where body.contains("verifyAndMigratePIN(") || body.contains("ParentPINProof.verify(") {
                if exemptions[name] != nil { continue }
                gates.append(name)
                XCTAssertTrue(body.contains("@AppStorage(PINLockoutPolicy.attemptsKey)")
                                && body.contains("@AppStorage(PINLockoutPolicy.lockedUntilKey)")
                                && body.contains("@AppStorage(PINLockoutPolicy.lastAttemptKey)"),
                              "\(name)（\(url.lastPathComponent)）比對家長 PIN 要用 PINLockoutPolicy 的共用 key")
                XCTAssertTrue(body.contains("ParentPINCandidates."),
                              "\(name) 接受的 PIN 集合要和其他閘相同（ParentPINCandidates）")
                XCTAssertFalse(body.contains("@State private var attempts"),
                               "\(name) 不能有自己的記憶體錯誤計數")
                XCTAssertFalse(body.contains("@State private var lockedUntil"),
                               "\(name) 不能有自己的記憶體鎖定時間")
            }
        }
        print("[Blockers1176ViewsPINGateTests] 比對家長 PIN 的閘：\(gates.sorted())")
        XCTAssertEqual(Set(gates), ["PINEntryView", "ParentPINGateSheet"],
                       "目前應只有兩個閘（選人頁 PINEntryView、共用 ParentPINGateSheet）；新增的閘要走同一組鎖定")
    }

    /// 兩個刪除／清除掛載點改掛共用的 `ParentPINGateSheet`，提示文字沿用原本的那一句。
    func testDeleteConfirmationMountsUseTheSharedGate() throws {
        let deleted = try source("Views/Launch/FamilyDeletedView.swift")
        XCTAssertTrue(deleted.contains("ParentPINGateSheet(family: family, subtitle: action.pinPrompt"))
        let settings = try source("Views/Parent/SettingsView.swift")
        XCTAssertTrue(settings.contains("ParentPINGateSheet(family: family, subtitle: SettingsView.pinPrompt(for: action)"))
        for path in ["Views/Launch/FamilyDeletedView.swift", "Views/Parent/SettingsView.swift"] {
            XCTAssertFalse(try source(path).contains("VerifyDeletePINView("), "\(path) 不再掛記憶體計數的 PIN 閘")
        }
    }
}
