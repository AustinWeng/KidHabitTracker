import XCTest
import SwiftUI
@testable import KidHabitTracker

/// 1.17.0 (1) 真機主執行緒堆疊溢位（EXC_BAD_ACCESS 在 guard page）的原始碼釘點。
///
/// 真機主執行緒堆疊只有 1 MB（模擬器 8 MB，所以模擬器永遠測不到）。SwiftUI 畫面若把很多
/// `private var xxx: some View` 計算屬性直接放進 body 的 List／VStack，那個 closure 會把每一塊的
/// 完整 view 值攤在自己的堆疊上（設定頁一個 frame 378 KB、總覽 129 KB），再加上 runtime 第一次
/// 實例化超深型別時的遞迴，iOS 27 的 TabView 在家長頁第一次渲染就把設定頁建起來，於是一進
/// 家長頁就當。修法是每個區塊各自一個 `struct`：外層只持有小 struct 值，內容等 SwiftUI 各自
/// 呼叫 body 時才在較小的 frame 產生。
///
/// 這支測試釘住「外層容器裡只有 struct 呼叫、沒有 `some View` 區塊屬性」，避免之後有人把區塊
/// 改回計算屬性。真正的堆疊量測在 `scratchpad/stack117/run_stack_gate.sh`（用
/// `-Xlinker -stack_size -Xlinker 0x80000` 建 App，把每個畫面 × 三種風格各開一次）；手繪塗鴉加回後
/// 用 `run_stack_gate_doodle.sh`（四種風格，多小的小孩的獎勵與日記、「我的」捲到風格卡）。
final class MainThreadStackGuardTests: XCTestCase {
    private func source(_ relativePath: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        guard let text = try? String(contentsOf: root.appendingPathComponent(relativePath), encoding: .utf8) else {
            throw XCTSkip("讀不到原始碼 \(relativePath)")
        }
        return text
    }

    /// 取 `struct <name>: View {` 到同縮排 `}` 之間的內容（頂層型別）。
    private func topLevelType(named name: String, in text: String) throws -> String {
        let lines = text.components(separatedBy: "\n")
        guard let start = lines.firstIndex(where: { $0.hasPrefix("struct \(name): View") }) else {
            throw XCTSkip("找不到 struct \(name)")
        }
        var end = start
        for index in (start + 1)..<lines.count where lines[index] == "}" {
            end = index
            break
        }
        return lines[start...end].joined(separator: "\n")
    }

    /// 設定頁：List 裡十個區塊都是 struct；`SettingsView` 本體不再有任何 `xxxSection: some View`。
    func testSettingsListHoldsOnlySectionStructs() throws {
        let text = try source("KidHabitTracker/Views/Parent/SettingsView.swift")
        let parent = try topLevelType(named: "SettingsView", in: text)
        for name in ["SettingsAppearanceSection", "SettingsPINSection", "SettingsChildrenSection",
                     "SettingsParentSection", "SettingsLevelSection", "SettingsRewardSection",
                     "SettingsNotificationSection", "SettingsSyncSection", "SettingsDataSection",
                     "SettingsAboutSection", "SettingsSheetContent"] {
            XCTAssertTrue(parent.contains("\(name)("), "SettingsView 應該呼叫 \(name)")
            XCTAssertTrue(text.contains("private struct \(name): View"), "\(name) 應該是獨立的 struct")
        }
        // 區塊不可以退回 `some View` 計算屬性（型別會攤進外層 closure）。
        let sectionProperty = try NSRegularExpression(pattern: #"private var [A-Za-z]+Section: some View"#)
        let range = NSRange(parent.startIndex..., in: parent)
        XCTAssertEqual(sectionProperty.numberOfMatches(in: parent, range: range), 0,
                       "SettingsView 本體不應再有 `xxxSection: some View` 計算屬性")
        // 不用 AnyView 當手段（會失去結構識別、整塊重繪）。
        XCTAssertFalse(text.contains("AnyView("), "SettingsView.swift 不應用 AnyView")
    }

    /// 總覽：ScrollView 的 VStack 裡每一張卡都是 struct；`DashboardView` 本體不再有卡片計算屬性。
    func testDashboardStackHoldsOnlyCardStructs() throws {
        let text = try source("KidHabitTracker/Views/Parent/DashboardView.swift")
        let parent = try topLevelType(named: "DashboardView", in: text)
        for name in ["ChildrenProgressSection", "WeeklySummaryCard", "GrowthCard", "TravelCard",
                     "AgreementCard", "MonthlyHistoryCard", "RedemptionHistorySection",
                     "PendingApprovalBanner", "PendingRedemptionBanner", "CloudKitFallbackBanner",
                     // 雙向開啟 G1：「有裝置想同步修改」橫幅（也是獨立 struct）。
                     "MemberJoinRequestBanner"] {
            XCTAssertTrue(parent.contains("\(name)("), "DashboardView 應該呼叫 \(name)")
            XCTAssertTrue(text.contains("private struct \(name): View"), "\(name) 應該是獨立的 struct")
        }
        let cardProperty = try NSRegularExpression(
            pattern: #"private var [A-Za-z]+(Card|Section|Banner): some View"#)
        let range = NSRange(parent.startIndex..., in: parent)
        XCTAssertEqual(cardProperty.numberOfMatches(in: parent, range: range), 0,
                       "DashboardView 本體不應再有卡片／區塊的 `some View` 計算屬性")
        XCTAssertFalse(text.contains("AnyView("), "DashboardView.swift 不應用 AnyView")
        // 截圖錨點留在父層（run_stack_gate.sh 與商店截圖都靠它們）。
        for anchor in [".id(\"growthCard\")", ".id(\"travelCard\")", ".id(\"redemptionHistory\")"] {
            XCTAssertTrue(parent.contains(anchor), "截圖錨點 \(anchor) 要留在 DashboardView")
        }
    }

    // MARK: - 畫面 body 的具體型別量測

    struct BodyTypeMetrics {
        /// `_typeName` 的長度（字元）。
        let length: Int
        /// 泛型巢狀深度（`<`／`(` 的最大巢狀）——runtime 第一次實例化這個型別時，
        /// `decodeMangledType` 的遞迴深度跟著它走。
        let depth: Int
        /// `ModifiedContent<` 出現幾次——大約是這個 body 在同一個 frame 裡要疊幾層修飾子。
        let modifiedContent: Int
    }

    /// `X.Body.self` 不用建出畫面就能拿到 body 的具體型別（opaque type 由 runtime 解成實際型別）。
    static func bodyTypeMetrics(_ type: Any.Type) -> BodyTypeMetrics {
        let name = _typeName(type, qualified: false)
        var depth = 0
        var maxDepth = 0
        for byte in name.utf8 {
            switch byte {
            case UInt8(ascii: "<"), UInt8(ascii: "("):
                depth += 1
                maxDepth = max(maxDepth, depth)
            case UInt8(ascii: ">"), UInt8(ascii: ")"):
                depth -= 1
            default:
                break
            }
        }
        return BodyTypeMetrics(length: name.utf8.count, depth: maxDepth,
                               modifiedContent: name.components(separatedBy: "ModifiedContent<").count - 1)
    }

    static let measuredScreens: [(label: String, type: Any.Type)] = [
        ("SettingsView", SettingsView.Body.self),
        ("DashboardView", DashboardView.Body.self),
        ("ApprovalQueueView", ApprovalQueueView.Body.self),
        ("TaskManagementView", TaskManagementView.Body.self),
        ("TaskCreationView", TaskCreationView.Body.self),
        ("RewardManagementView", RewardManagementView.Body.self),
        ("RewardCreationView", RewardCreationView.Body.self),
        ("TravelMemoryView", TravelMemoryView.Body.self),
        ("AgreementSheetView", AgreementSheetView.Body.self),
        ("ParentTabView", ParentTabView.Body.self),
        ("GrowthTrackingView", GrowthTrackingView.Body.self),
        ("ProfilePickerView", ProfilePickerView.Body.self),
        ("ChildTabView", ChildTabView.Body.self),
        ("TodayView", TodayView.Body.self),
        ("RewardShopView", RewardShopView.Body.self),
        ("DiaryListView", DiaryListView.Body.self),
        ("MyProfileView", MyProfileView.Body.self),
        // 手繪塗鴉加回後「我的」頁與設定頁的兩張切換卡也各多一條 1.16 的畫法，一起量。
        // 縮圖的四種畫法拆在 VisualStylePreviewCanvas（VisualStylePreview 的三條分支只放它的名字）。
        ("VisualStyleSwitcher", VisualStyleSwitcher.Body.self),
        ("DoodlePaletteSwitcher", DoodlePaletteSwitcher.Body.self),
        ("VisualStylePreview", VisualStylePreview.Body.self),
        ("VisualStylePreviewCanvas", VisualStylePreviewCanvas.Body.self),
        // 雙向開啟 WP-Q：開關打開之後所有人都會看到的雙向同步畫面（512 KB 主執行緒堆疊閘門的雙向畫面清單）。
        ("MemberActivationView", MemberActivationView.Body.self),
        ("FamilyMembersView", FamilyMembersView.Body.self),
        ("RecentDeletionsView", RecentDeletionsView.Body.self),
        ("SyncConfirmationCardsView", SyncConfirmationCardsView.Body.self),
        ("RemovedFromFamilyView", RemovedFromFamilyView.Body.self),
        ("SyncLabView", SyncLabView.Body.self),
    ]

    /// 只印出來（`[bodyTypeMetrics]` 開頭），供修前／修後比較；門檻在下一支。
    func testPrintBodyTypeMetrics() {
        for screen in Self.measuredScreens {
            let metrics = Self.bodyTypeMetrics(screen.type)
            print("[bodyTypeMetrics] \(screen.label)\tlength=\(metrics.length)\tdepth=\(metrics.depth)\tmodifiedContent=\(metrics.modifiedContent)")
        }
    }

    /// 當過機（或在 512 KB 堆疊下溢位過）的四個畫面：body 型別不能再長回去。
    ///
    /// | 畫面 | 8bc5538（修前） | 修後 | 門檻 |
    /// |---|---|---|---|
    /// | SettingsView | 深度 74、ModifiedContent 372 | 50、63 | 60、100 |
    /// | DashboardView | 48、289 | 21、18 | 32、60 |
    /// | TravelMemoryView | 45、82 | 19、19 | 32、45 |
    /// | AgreementSheetView | 42、94 | 16、10 | 30、45 |
    ///
    /// 門檻只是絆線：把區塊寫回 `some View` 計算屬性會一下子超過；正常加幾個修飾子不會。
    /// 真的要調高之前，先跑 `scratchpad/stack117/run_stack_gate_doodle.sh --stack 0x80000`（Debug 與
    /// ReleaseHooks 各一次，iOS 26／27 各一台），76 個案例（19 個畫面 × 四種風格）都過才調。
    func testCrashScreensBodyTypesStayShallow() {
        let limits: [(label: String, type: Any.Type, depth: Int, modifiedContent: Int)] = [
            ("SettingsView", SettingsView.Body.self, 60, 100),
            ("DashboardView", DashboardView.Body.self, 32, 60),
            ("TravelMemoryView", TravelMemoryView.Body.self, 32, 45),
            ("AgreementSheetView", AgreementSheetView.Body.self, 30, 45),
        ]
        for limit in limits {
            let metrics = Self.bodyTypeMetrics(limit.type)
            XCTAssertLessThanOrEqual(metrics.depth, limit.depth,
                                     "\(limit.label) 的 body 型別巢狀深度 \(metrics.depth) 超過 \(limit.depth)：區塊請寫成 struct")
            XCTAssertLessThanOrEqual(metrics.modifiedContent, limit.modifiedContent,
                                     "\(limit.label) 的 body 疊了 \(metrics.modifiedContent) 層 ModifiedContent，超過 \(limit.modifiedContent)：區塊請寫成 struct")
        }
    }

    /// 手繪塗鴉加回後多了一條 1.16 畫法的畫面：body 型別不能再長。
    ///
    /// | 畫面 | 839c63a（沒有塗鴉） | 加回塗鴉 | 門檻 |
    /// |---|---|---|---|
    /// | MyProfileView | 深度 51、ModifiedContent 87 | 48、135（legacyBody＋styledBody） | 56、160 |
    /// | RewardShopView | 37、70 | 35、108（legacyBody＋styledBody） | 42、130 |
    /// | VisualStyleSwitcher | 34、59 | 38、72 | 44、90 |
    /// | VisualStylePreview | 25、151 | 32、255 → 拆出 VisualStylePreviewCanvas 後 12、18 | 20、40 |
    ///
    /// 縮圖的四種畫法原本是計算屬性，body 的三條分支各攤一份；拆成 struct 之後 body 只剩名字。
    /// 門檻和上一支一樣只是絆線，512 KB 閘門（`run_stack_gate_doodle.sh`，四種風格）全過的數字。
    func testDoodleScreensBodyTypesStayShallow() {
        let limits: [(label: String, type: Any.Type, depth: Int, modifiedContent: Int)] = [
            ("MyProfileView", MyProfileView.Body.self, 56, 160),
            ("RewardShopView", RewardShopView.Body.self, 42, 130),
            ("VisualStyleSwitcher", VisualStyleSwitcher.Body.self, 44, 90),
            ("VisualStylePreview", VisualStylePreview.Body.self, 20, 40),
        ]
        for limit in limits {
            let metrics = Self.bodyTypeMetrics(limit.type)
            XCTAssertLessThanOrEqual(metrics.depth, limit.depth,
                                     "\(limit.label) 的 body 型別巢狀深度 \(metrics.depth) 超過 \(limit.depth)：區塊請寫成 struct")
            XCTAssertLessThanOrEqual(metrics.modifiedContent, limit.modifiedContent,
                                     "\(limit.label) 的 body 疊了 \(metrics.modifiedContent) 層 ModifiedContent，超過 \(limit.modifiedContent)：區塊請寫成 struct")
        }
    }

    /// 雙向開啟 WP-Q：開關打開之後所有人都會看到的雙向同步畫面，512 KB 閘門（Debug，iOS 26.5／27.0，四種風格，
    /// 根畫面入口與家長區自動跳出兩條路）溢位過的那一頁：body 型別不能再長回去。
    ///
    /// | 畫面 | 雙向開啟前（WP-H） | 拆成 struct 後 | 門檻 |
    /// |---|---|---|---|
    /// | MemberActivationView（§6「開始雙向同步之前」） | 深度 43、ModifiedContent 199 | 18、18 | 26、40 |
    ///
    /// 其餘雙向畫面在同一個閘門都過（`testPrintBodyTypeMetrics` 印得到數字），沒有設門檻。
    func testTwoWaySyncScreensBodyTypesStayShallow() {
        let limits: [(label: String, type: Any.Type, depth: Int, modifiedContent: Int)] = [
            ("MemberActivationView", MemberActivationView.Body.self, 26, 40),
        ]
        for limit in limits {
            let metrics = Self.bodyTypeMetrics(limit.type)
            XCTAssertLessThanOrEqual(metrics.depth, limit.depth,
                                     "\(limit.label) 的 body 型別巢狀深度 \(metrics.depth) 超過 \(limit.depth)：區塊請寫成 struct")
            XCTAssertLessThanOrEqual(metrics.modifiedContent, limit.modifiedContent,
                                     "\(limit.label) 的 body 疊了 \(metrics.modifiedContent) 層 ModifiedContent，超過 \(limit.modifiedContent)：區塊請寫成 struct")
        }
    }

    /// 其他家長分頁與 1.17 的兩個大頁：容器裡只有 struct。
    func testOtherParentScreensSplitIntoStructs() throws {
        let expectations: [(file: String, parent: String, structs: [String])] = [
            ("KidHabitTracker/Views/Parent/RewardManagementView.swift", "RewardManagementView",
             ["RewardManagementList", "PendingRedemptionsSection", "RewardCatalogSection"]),
            ("KidHabitTracker/Views/Parent/TaskManagementView.swift", "TaskManagementView",
             ["TaskAssignmentList", "ChildAssignmentsSection"]),
            ("KidHabitTracker/Views/Parent/ApprovalQueueView.swift", "ApprovalQueueView",
             ["ApprovalTaskList", "PendingApprovalSection", "WeekReviewedSection"]),
            ("KidHabitTracker/Views/Parent/Travel/TravelMemoryView.swift", "TravelMemoryView",
             ["TravelMemoryContent", "TravelStoreUnavailableBanner", "TravelTripsSection", "TravelEmptyState",
              "TravelEmptyIntroCard", "TravelHowItWorksCard"]),
            ("KidHabitTracker/Views/Parent/AgreementSheetView.swift", "AgreementSheetView",
             ["AgreementNewForm", "AgreementFormHeader", "AgreementReasonCard", "AgreementDeductionCard",
              "AgreementMakeupCard"]),
            // 雙向開啟 WP-Q：§6「開始雙向同步之前」在 512 KB 閘門溢位（Debug，iOS 26.5／27.0，四種風格）。
            ("KidHabitTracker/Views/Parent/MemberActivationView.swift", "MemberActivationView",
             ["MemberActivationContent", "MemberActivationHeader", "MemberActivationReviewBody",
              "MemberActivationPendingStarsNotice", "MemberActivationChangeSection", "MemberActivationStarSection",
              "MemberActivationLocalOnlyChildrenCard", "MemberActivationNicknameCard", "MemberActivationReviewFooter",
              "MemberActivationActionButtons", "MemberActivationProgressCard", "MemberActivationLockedCard",
              "MemberActivationActivatedCard", "MemberActivationDeclinedCard", "MemberActivationFailedCard"]),
        ]
        for expectation in expectations {
            let text = try source(expectation.file)
            for name in expectation.structs {
                XCTAssertTrue(text.contains("private struct \(name): View"),
                              "\(expectation.file) 應該有 struct \(name)")
            }
            XCTAssertFalse(text.contains("AnyView("), "\(expectation.file) 不應用 AnyView")
        }
        // §6 畫面本體：卡片不可以退回 `some View` 計算屬性／函式（型別會攤進 ScrollView 的 closure）。
        let activation = try topLevelType(named: "MemberActivationView",
                                          in: try source("KidHabitTracker/Views/Parent/MemberActivationView.swift"))
        let cardProperty = try NSRegularExpression(pattern: #"private (var|func) [A-Za-z]+(\(.*\))?( -> some View|: some View)"#)
        XCTAssertEqual(cardProperty.numberOfMatches(in: activation, range: NSRange(activation.startIndex..., in: activation)), 0,
                       "MemberActivationView 本體不應再有卡片的 `some View` 計算屬性或函式")
        XCTAssertTrue(activation.contains("MemberActivationContent("))
    }
}
