import XCTest
@testable import KidHabitTracker

/// 1.16 PR2-U 旅行回憶家庭共享 — 三語文案：
/// TravelShareError 每個 case 的 localizedTitle／localizedHint 都非空、標題彼此不同，
/// 而且在 app bundle 編譯出的 zh-Hant／en／ja Localizable.strings 都找得到對應 key。
/// 測試不假設模擬器語言：先從三張表反查「哪個 key 的值等於目前回傳的字串」
/// （%@ 之類的佔位符正規化），再驗那個 key 三語齊全。合併後 E 的 TravelShareError
/// 實作換了文案，這支測試照樣成立（只要三語都有進 catalog）。
final class TravelShareUITextTests: XCTestCase {

    private static let languages = ["zh-Hant", "en", "ja"]

    /// 全部 case（unknown 帶一個辨識用訊息）。
    private static let allErrors: [TravelShareError] = [
        .notSignedIn, .network, .ownerQuotaExceeded, .myQuotaExceeded,
        .permissionDenied, .schemaNewer, .zoneMissing, .removedByOwner,
        .travelStoreUnavailable, .zoneDeletedByUser, .unknown("UNIT-TEST-DETAIL"),
    ]

    /// lproj → (key → value)
    private var tables: [String: [String: String]] = [:]

    override func setUpWithError() throws {
        try super.setUpWithError()
        for lang in Self.languages {
            let path = try XCTUnwrap(
                Bundle.main.path(forResource: lang, ofType: "lproj"),
                "\(lang).lproj missing from app bundle — String Catalog not compiled?"
            )
            let bundle = try XCTUnwrap(Bundle(path: path))
            let url = try XCTUnwrap(bundle.url(forResource: "Localizable", withExtension: "strings"),
                                    "\(lang).lproj/Localizable.strings missing")
            var dict = try XCTUnwrap(NSDictionary(contentsOf: url) as? [String: String],
                                     "\(lang) Localizable.strings not readable")
            // 帶複數 substitution 的 key（en 的「%lld participants」）編進 .stringsdict
            // 而不是 .strings：一併納入（值用 NSStringLocalizedFormatKey 那行代表）。
            if let dictURL = bundle.url(forResource: "Localizable", withExtension: "stringsdict"),
               let stringsdict = NSDictionary(contentsOf: dictURL) as? [String: Any] {
                for (key, entry) in stringsdict where dict[key] == nil {
                    guard let entry = entry as? [String: Any],
                          let format = entry["NSStringLocalizedFormatKey"] as? String else {
                        dict[key] = "(stringsdict)"
                        continue
                    }
                    // 把 %#@name@ 展開成 other 形（%arg → %lld），讓英文執行環境下
                    // 的「2 participants」也能反查回 key。
                    var expanded = format
                    for (name, sub) in entry where name != "NSStringLocalizedFormatKey" {
                        guard let sub = sub as? [String: Any], let other = sub["other"] as? String else { continue }
                        expanded = expanded.replacingOccurrences(
                            of: "%#@\(name)@",
                            with: other.replacingOccurrences(of: "%arg", with: "%lld")
                        )
                    }
                    dict[key] = expanded
                }
            }
            tables[lang] = dict
        }
    }

    // MARK: helpers

    /// 佔位符正規化：`%@`／`%1$@`／`%lld`／`%2$lld` 全部換成同一個記號，好把
    /// 「請稍後再試。（UNIT-TEST-DETAIL）」對回 key「請稍後再試。（%@）」。
    private func normalized(_ text: String) -> String {
        var result = text
        // 先處理有位置編號的，再處理無編號的。
        for pattern in [#"%\d+\$@"#, #"%\d+\$lld"#, #"%\d+\$d"#, "%@", "%lld", "%d"] {
            result = result.replacingOccurrences(of: pattern, with: "«»", options: .regularExpression)
        }
        return result
    }

    /// 回傳的執行期字串（任一語言）→ catalog key。用「值＝字串」或「值的佔位符
    /// 換成任意內容後能匹配」反查；找不到就 nil。
    private func catalogKey(forRuntimeString runtime: String) -> String? {
        for lang in Self.languages {
            for (key, value) in tables[lang] ?? [:] {
                if value == runtime { return key }
                let template = normalized(value)
                guard template != value else { continue }
                // 只剩佔位符的值（en 的「%lld」）會匹配任何字串：跳過，靠其他語言反查。
                guard !template.replacingOccurrences(of: "«»", with: "")
                    .trimmingCharacters(in: .whitespaces).isEmpty else { continue }
                // 佔位符 → 任意內容的 regex
                let escaped = NSRegularExpression.escapedPattern(for: template)
                    .replacingOccurrences(of: "«»", with: ".+?")
                if runtime.range(of: "^\(escaped)$", options: .regularExpression) != nil {
                    return key
                }
            }
        }
        return nil
    }

    private func assertLocalizedInAllLanguages(_ runtime: String, label: String,
                                               file: StaticString = #filePath, line: UInt = #line) {
        guard let key = catalogKey(forRuntimeString: runtime) else {
            XCTFail("\(label)「\(runtime)」不在任何一語的 Localizable.strings 裡（String(localized:) 沒進 catalog？）",
                    file: file, line: line)
            return
        }
        for lang in Self.languages {
            let value = tables[lang]?[key]
            XCTAssertNotNil(value, "\(label) key「\(key)」缺 \(lang) 翻譯", file: file, line: line)
            XCTAssertFalse((value ?? "").isEmpty, "\(label) key「\(key)」的 \(lang) 翻譯是空字串", file: file, line: line)
        }
    }

    // MARK: TravelShareError

    func testErrorTitlesAreNonEmptyAndDistinct() {
        let titles = Self.allErrors.map(\.localizedTitle)
        for (error, title) in zip(Self.allErrors, titles) {
            XCTAssertFalse(title.trimmingCharacters(in: .whitespaces).isEmpty, "\(error) 的 localizedTitle 是空的")
        }
        XCTAssertEqual(Set(titles).count, titles.count, "錯誤標題必須彼此不同：\(titles)")
    }

    func testErrorHintsAreNonEmpty() {
        for error in Self.allErrors {
            XCTAssertFalse(error.localizedHint.trimmingCharacters(in: .whitespaces).isEmpty,
                           "\(error) 的 localizedHint 是空的")
        }
    }

    func testUnknownHintCarriesTheUnderlyingMessage() {
        XCTAssertTrue(TravelShareError.unknown("UNIT-TEST-DETAIL").localizedHint.contains("UNIT-TEST-DETAIL"))
    }

    func testErrorTitlesExistInAllThreeLanguages() {
        for error in Self.allErrors {
            assertLocalizedInAllLanguages(error.localizedTitle, label: "\(error) 標題")
        }
    }

    func testErrorHintsExistInAllThreeLanguages() {
        for error in Self.allErrors {
            assertLocalizedInAllLanguages(error.localizedHint, label: "\(error) 說明")
        }
    }

    // MARK: UI 文案（TravelShareUIText，UI 端）

    func testRoleAndPhaseTextsExistInAllThreeLanguages() {
        for role in [TravelShareRole.none, .owner, .participant] {
            assertLocalizedInAllLanguages(TravelShareUIText.roleText(role), label: "角色 \(role)")
        }
        for phase in [TravelSharePhase.disabled, .idle, .waitingForOwner, .syncing(progress: nil)] {
            assertLocalizedInAllLanguages(TravelShareUIText.phaseText(phase), label: "階段 \(phase)")
            assertLocalizedInAllLanguages(TravelShareUIText.diagnosticsPhaseText(phase), label: "診斷階段 \(phase)")
        }
        assertLocalizedInAllLanguages(TravelShareUIText.lastSyncText(nil), label: "尚未同步")
        assertLocalizedInAllLanguages(TravelShareUIText.lastSyncValueText(nil), label: "尚未同步（值）")
        assertLocalizedInAllLanguages(TravelShareUIText.participantCountText(2), label: "參與者數")
        assertLocalizedInAllLanguages(TravelShareUIText.participantCountValueText(2), label: "參與者數（值）")
        assertLocalizedInAllLanguages(TravelShareUIText.lastSyncText(Date()), label: "最後同步 %@")
        assertLocalizedInAllLanguages(TravelShareUIText.zoneText(role: .owner, familyCode: "ABC123"), label: "zone owner")
        assertLocalizedInAllLanguages(TravelShareUIText.zoneText(role: .participant, familyCode: "ABC123"), label: "zone participant")
        assertLocalizedInAllLanguages(TravelShareUIText.zoneText(role: .none, familyCode: ""), label: "zone none")
    }

    func testParticipantTextsExistInAllThreeLanguages() {
        let me = TravelShareParticipant(id: "a", isOwner: false, isMe: true, acceptanceStatus: "accepted", permission: "readWrite")
        let owner = TravelShareParticipant(id: "b", isOwner: true, isMe: false, acceptanceStatus: "pending", permission: "readOnly")
        let other = TravelShareParticipant(id: "c", isOwner: false, isMe: false, acceptanceStatus: "removed", permission: "readWrite")
        for participant in [me, owner, other] {
            assertLocalizedInAllLanguages(TravelShareUIText.participantName(participant), label: "參與者名稱")
            assertLocalizedInAllLanguages(TravelShareUIText.acceptanceText(participant.acceptanceStatus), label: "接受狀態")
            assertLocalizedInAllLanguages(TravelShareUIText.permissionText(participant.permission), label: "權限")
        }
        // 未知 raw 值原樣回傳（不進 catalog）
        XCTAssertEqual(TravelShareUIText.acceptanceText("weird"), "weird")
        XCTAssertEqual(TravelShareUIText.permissionText("weird"), "weird")
    }

    func testPhaseTextUsesPhotoIndexNotPercent() {
        var counter = TravelShareProgressCounter()
        counter.update(phase: .syncing(progress: 0.4), pendingUpload: 4, pendingDownload: 3)
        let text = TravelShareUIText.phaseText(.syncing(progress: 0.4), counter: counter)
        XCTAssertTrue(text.contains("1"), text)
        XCTAssertTrue(text.contains("7"), text)
        XCTAssertFalse(text.contains("%"), "同步進度不用百分比：\(text)")
        assertLocalizedInAllLanguages(text, label: "第 k／n 張")
    }
}
