import XCTest
import SwiftUI
import SwiftData
@testable import KidHabitTracker

/// 1.17 塗鴉加回 WP-C：小孩端「獎勵商店」（RewardShopView）在手繪塗鴉／經典簡約走 1.16
/// （970e021）原樣的 `legacyBody`，糖果貼紙／清爽繪本走 `styledBody`；legacy 版也接上
/// 1.17 的行為修正（目錄順序、已申請的卡擋重複申請但不畫標記、storedSymbol 圖示、
/// `StarEventRecorder` 的存檔流程、整張卡合併朗讀），畫面一個像素都不動。
///
/// 1. `bodyVariant(for:)`：doodle／classic → legacy，candy／storybook → styled；
///    `body` 真的用它分支（原始碼守則）。
/// 2. legacy 區塊是 1.16 的畫法：系統大標、−1.5° 餘額卡、本週兩張 systemBackground 白卡在
///    獎勵格上方、外層間距 20、`LegacyRewardCardView`（±1.5°、墨框、0.55）；不碰 1.17 的
///    tokens／doodleCardStyle／本週星星兩格／已申請橫幅；styled 區塊維持 1.17 結構。
/// 3. legacy 卡不畫已申請標記（渲染逐像素相同）但擋重複申請（`forwardsTap`）。
/// 4. 兌換與存檔走 `StarEventRecorder` 流程，兩條路共用同一個外殼與 `redeemSelected`。
@MainActor
final class RewardShopLegacyLookTests: XCTestCase {

    // MARK: - 1. 分支對應

    func testLegacyLookStylesUseLegacyBody() {
        XCTAssertEqual(RewardShopView.bodyVariant(for: .doodle), .legacy, "手繪塗鴉走 1.16 原樣")
        XCTAssertEqual(RewardShopView.bodyVariant(for: .classic), .legacy,
                       "經典簡約在 ParentTabView 之外也是 1.16 手繪（小孩端不會拿到，但規則要一致）")
        XCTAssertEqual(RewardShopView.bodyVariant(for: .candy), .styled)
        XCTAssertEqual(RewardShopView.bodyVariant(for: .storybook), .styled)
        for style in VisualStyle.allCases {
            XCTAssertEqual(RewardShopView.bodyVariant(for: style) == .legacy, style.isLegacyLook,
                           "\(style) 的分支必須跟 isLegacyLook 一致")
        }
    }

    func testBodyBranchesOnBodyVariant() throws {
        let text = try source()
        let body = try slice(text, from: "    var body: some View {", to: "    enum BodyVariant")
        XCTAssertTrue(body.contains("switch Self.bodyVariant(for: visualStyle)"), "body 用 bodyVariant 分支")
        XCTAssertNotNil(body.range(of: #"case \.legacy:\s*legacyBody"#, options: .regularExpression),
                        "legacy 分支接 legacyBody")
        XCTAssertNotNil(body.range(of: #"case \.styled:\s*styledBody"#, options: .regularExpression),
                        "styled 分支接 styledBody")
        XCTAssertTrue(text.contains("style.isLegacyLook ? .legacy : .styled"), "對應規則就是 isLegacyLook")
        XCTAssertFalse(text.contains("不再保留 1.16 的手繪分支"), "檔頭註解不能再說「不再保留 1.16 的手繪分支」")
        XCTAssertFalse(text.contains("一律走新畫法"), "檔頭註解不能再說「一律走新畫法」")
    }

    // MARK: - 2. legacy 是 1.16 的畫法；styled 維持 1.17

    func testLegacyBodyKeeps116Layout() throws {
        let legacy = try legacySection()
        let code = codeOnly(legacy)
        XCTAssertTrue(code.contains(".navigationTitle(\"獎勵商店\")"), "1.16 是系統大標")
        XCTAssertFalse(code.contains("navigationBarTitleDisplayMode(.inline)"), "1.16 不是 inline 標題")
        for gone in ["shopHeader", "weeklyStarsCard", "starTile(", "pendingRedemptionBanner",
                     "StyleSectionHeader", "可以換的獎勵", "weekRangeText"] {
            XCTAssertFalse(code.contains(gone), "1.16 沒有 \(gone)（本週星星兩格、已申請橫幅、區塊標題都不顯示）")
        }
        XCTAssertTrue(code.contains("VStack(spacing: 20) {"), "外層間距 20")
        XCTAssertTrue(code.contains("], spacing: 16) {"), "獎勵格距 16")
        XCTAssertTrue(code.contains("DoodleCard(tilt: -1.5) {"), "餘額卡 −1.5° 傾斜")
        XCTAssertTrue(code.contains("MascotView(mood: .happy, size: 60, accent: Color.doodleCreamDeep)"), "星寶 60pt 奶油色")
        XCTAssertTrue(code.contains(".rotationEffect(.degrees(3))"), "星寶轉 +3°")
        XCTAssertTrue(code.contains(".font(.doodleDisplay(34))"), "餘額大數字 34")
        XCTAssertTrue(code.contains(".font(.doodleDisplay(28))"), "餘額星星 28")
        XCTAssertEqual(occurrences(of: ".fill(Color(.systemBackground))", in: code), 2, "本週獲得／已兌換兩張系統白卡")
        XCTAssertEqual(occurrences(of: "RoundedRectangle(cornerRadius: 16)", in: code), 2, "白卡圓角 16")
        XCTAssertEqual(occurrences(of: ".shadow(color: .black.opacity(0.05), radius: 8, y: 4)", in: code), 2, "白卡淡影")
        XCTAssertTrue(code.contains("Circle().fill(Color.forCategory(task.taskCategory).opacity(0.15))"), "任務圖示圓底 1.16 色")
        XCTAssertTrue(code.contains("Circle().fill(Color.appPrimary.opacity(0.12))"), "兌換圖示圓底 1.16 色")
        XCTAssertTrue(code.contains("DoodleCard(tilt: -1) {"), "星星不足提示 −1° 傾斜卡")
        XCTAssertTrue(code.contains("MascotView(mood: .happy, size: 46, accent: Color.doodleCreamDeep)"), "提示星寶 46pt 奶油色")
        XCTAssertTrue(code.contains(".font(.doodleHandwrite(17))"), "提示標題手寫字 17")
        XCTAssertEqual(occurrences(of: "LegacyRewardCardView(", in: code), 1, "獎勵格用 1.16 的卡")
        XCTAssertNil(code.range(of: #"(?<!Legacy)RewardCardView\("#, options: .regularExpression),
                     "legacy 不用 1.17 重寫版的 RewardCardView")
        XCTAssertTrue(code.contains(".modifier(chrome(historyTint: Color.appPrimary))"), "共用外殼；1.16 兌換紀錄圖示是 appPrimary")
        for forbidden in ["tokens.", "doodleCardStyle", ".styleDisplay(", ".styleTitle(", ".styleBody(",
                          ".styleCaption(", ".styleHeadline(", ".styleNumber(", "StyleStar", "StarBadge",
                          "highlighterMark"] {
            XCTAssertFalse(code.contains(forbidden), "legacy 不碰 1.17 的 \(forbidden)")
        }

        // 區塊順序照 1.16：餘額卡、本週獲得、本週已兌換、獎勵格（1.17 把明細移到獎勵格下方）。
        let body = try slice(code, from: "private var legacyBody: some View {", to: "private var legacyBalanceHeader")
        let order = ["legacyBalanceHeader", "legacyWeeklyEarnedSection", "legacyWeeklyRedeemedSection",
                     "LazyVGrid", "LegacyRewardCardView(", "legacyInsufficientStarsToast"]
        var positions: [String.Index] = []
        for name in order {
            positions.append(try XCTUnwrap(body.range(of: name), "legacyBody 少了 \(name)").lowerBound)
        }
        XCTAssertEqual(positions, positions.sorted(), "區塊順序：餘額卡、本週獲得、本週已兌換、獎勵格、提示")
    }

    func testLegacyRewardCardKeeps116Look() throws {
        let card = codeOnly(try legacyCardSection())
        XCTAssertTrue(card.contains("canAfford ? theme.pink : theme.creamDeep"), "可換粉色卡、買不起奶油色卡")
        XCTAssertTrue(card.contains("DoodleCard(background: accent, tilt: canAfford ? -1.5 : 1.5) {"), "±1.5° 旋轉")
        XCTAssertTrue(card.contains(".opacity(canAfford ? 1.0 : 0.55)"), "買不起整張 0.55")
        XCTAssertTrue(card.contains(".overlay(Circle().stroke(theme.ink, lineWidth: 2.5))"), "墨框圖示圓")
        XCTAssertTrue(card.contains(".overlay(Capsule().stroke(theme.ink, lineWidth: 2))"), "墨框價格膠囊")
        XCTAssertTrue(card.contains(".background(Circle().fill(theme.paper))"))
        XCTAssertTrue(card.contains(".background(Capsule().fill(theme.paper))"))
        XCTAssertEqual(occurrences(of: ".font(.doodleHandwrite(16))", in: card), 2, "標題與價格都是手寫字 16")
        XCTAssertTrue(card.contains(".font(.system(size: 30, weight: .bold))"), "圖示 30pt")
        XCTAssertTrue(card.contains(".foregroundStyle(theme.gold)"), "星星用 theme.gold")
        XCTAssertTrue(card.contains("VStack(spacing: 10) {"))
        XCTAssertTrue(card.contains(".padding(14)"))
        XCTAssertTrue(card.contains("@Environment(\\.doodleTheme) private var theme"))
        for forbidden in ["tokens", "doodleCardStyle", "waitingPill", "redeemButton", "shortfallTile", "hourglass",
                          "我要換", "還差", ".style", "visualStyle", "index"] {
            XCTAssertFalse(card.contains(forbidden), "1.16 卡不碰 1.17 的 \(forbidden)")
        }
        // 畫面那一段（DoodleCard 到 buttonStyle）完全不看 isPending：已申請不畫標記。
        let visual = try slice(card, from: "DoodleCard(background: accent", to: ".buttonStyle(.plain)")
        XCTAssertFalse(visual.contains("isPending"), "已申請的卡照 1.16 不畫標記")
    }

    func testStyledBodyKeeps117Layout() throws {
        let styled = try styledSection()
        XCTAssertTrue(styled.contains(".navigationBarTitleDisplayMode(.inline)"))
        for kept in ["shopHeader", "weeklyStarsCard", "pendingRedemptionBanner(redemption)",
                     "StyleSectionHeader(title: \"可以換的獎勵\"", "VStack(spacing: 14) {", "], spacing: 12) {",
                     "index: index,", "isPending: pendingRewardIDs.contains(reward.id)",
                     ".modifier(chrome(historyTint: tokens.inkSoft))"] {
            XCTAssertTrue(styled.contains(kept), "styled 少了 1.17 的 \(kept)")
        }
        XCTAssertFalse(styled.lowercased().contains("legacy"), "styled 不混進 legacy 區塊")
        XCTAssertFalse(styled.contains("Color(.systemBackground)"), "styled 沒有 1.16 的系統白卡")
    }

    // MARK: - 3. legacy 卡：擋重複申請、不畫標記

    func testLegacyCardBlocksDuplicateRequestWithoutDrawingAMarker() throws {
        XCTAssertFalse(LegacyRewardCardView.forwardsTap(isPending: true), "已申請：點了不轉發（擋重複申請）")
        XCTAssertTrue(LegacyRewardCardView.forwardsTap(isPending: false), "沒申請：點了照常轉發")

        let card = codeOnly(try legacyCardSection())
        XCTAssertNotNil(card.range(of: #"Button \{\s*if Self\.forwardsTap\(isPending: isPending\) \{ onTap\(\) \}"#,
                                   options: .regularExpression),
                        "Button 的 action 用 forwardsTap 擋")
        XCTAssertTrue(codeOnly(try legacySection()).contains("isPending: pendingRewardIDs.contains(reward.id)"),
                      "呼叫端真的把已申請狀態餵進 1.16 卡")

        // 渲染：已申請與否，塗鴉卡逐像素相同；B／C 卡則畫出「等爸媽確認」（對照，證明方法抓得到標記）。
        let container = try makeContainer()
        let context = ModelContext(container)
        let family = Family(name: "家", parentPIN: "0000")
        context.insert(family)
        let reward = Reward(family: family, title: "看卡通", iconName: "tv", cost: 10, tier: .small)
        context.insert(reward)

        func legacyCard(pending: Bool) -> some View {
            LegacyRewardCardView(reward: reward, canAfford: true, balance: 20, isPending: pending) {}
                .environment(\.visualStyle, .doodle)
                .environment(\.doodleTheme, DoodleTheme.resolve(style: .doodle, palette: .blue))
                .frame(width: 180)
        }
        let plain = try XCTUnwrap(RenderedPixels(legacyCard(pending: false), scale: 2))
        let pending = try XCTUnwrap(RenderedPixels(legacyCard(pending: true), scale: 2))
        XCTAssertGreaterThan(plain.width, 0)
        XCTAssertTrue(plain.samePixels(as: pending), "1.16 卡的已申請狀態不改任何像素")

        func styledCard(pending: Bool) -> some View {
            RewardCardView(reward: reward, index: 0, canAfford: true, balance: 20, isPending: pending) {}
                .environment(\.visualStyle, .candy)
                .environment(\.styleTokens, StyleTokens.resolve(style: .candy, palette: .blue))
                .environment(\.doodleTheme, DoodleTheme.resolve(style: .candy, palette: .blue))
                .frame(width: 180)
        }
        let styledPlain = try XCTUnwrap(RenderedPixels(styledCard(pending: false), scale: 2))
        let styledPending = try XCTUnwrap(RenderedPixels(styledCard(pending: true), scale: 2))
        XCTAssertFalse(styledPlain.samePixels(as: styledPending), "對照：B／C 卡的已申請狀態畫得出來")
    }

    // MARK: - 4. legacy 接上的行為修正、兌換走 StarEventRecorder

    func testLegacyBodyCarriesBehaviourFixes() throws {
        let text = try source()
        // 目錄順序：兩條路都吃 activeRewards（sortedInCatalogOrder）。
        let active = try slice(text, from: "private var activeRewards: [Reward] {", to: "    }")
        XCTAssertTrue(active.contains("rewards.sortedInCatalogOrder().filter { $0.isActive }"))
        let legacy = codeOnly(try legacySection())
        XCTAssertTrue(legacy.contains("ForEach(activeRewards, id: \\.id) { reward in"), "legacy 獎勵格用 activeRewards")

        // storedSymbol 取代 1.16 的 Image(systemName:)（三處）。
        XCTAssertTrue(legacy.contains("Image(storedSymbol: task.taskIcon)"), "本週任務圖示走 storedSymbol")
        XCTAssertTrue(legacy.contains("Image(storedSymbol: redemption.rewardIcon)"), "本週兌換圖示走 storedSymbol")
        XCTAssertFalse(legacy.contains("Image(systemName: task.taskIcon)"))
        XCTAssertFalse(legacy.contains("Image(systemName: redemption.rewardIcon)"))
        let card = codeOnly(try legacyCardSection())
        XCTAssertTrue(card.contains("Image(storedSymbol: reward.iconName)"), "獎勵卡圖示走 storedSymbol")
        XCTAssertFalse(card.contains("Image(systemName: reward.iconName)"))
        XCTAssertEqual(StoredSymbol.displayName("ferriswheel"), "ticket.fill", "1.16 預設獎勵的失效符號有替代")

        // 合併朗讀：整張卡一個 VoiceOver 元素，三態文字和 B／C 卡共用同一個函數。
        XCTAssertTrue(card.contains(".accessibilityElement(children: .combine)"))
        XCTAssertTrue(card.contains(".accessibilityLabel(RewardCardView.accessibilityText("))
        let styledCard = try slice(text, from: "struct RewardCardView: View {", to: "struct LegacyRewardCardView: View {")
        XCTAssertTrue(styledCard.contains("Self.accessibilityText(reward: reward, balance: balance, canAfford: canAfford, isPending: isPending)"),
                      "B／C 卡也用同一個函數")
    }

    func testRedeemFlowUsesStarEventRecorderNotBareSave() throws {
        let text = try source()
        let code = codeOnly(text)
        XCTAssertFalse(code.contains("try? modelContext.save()"), "1.16 的靜默存檔不能留在程式裡")
        XCTAssertEqual(occurrences(of: "try modelContext.save()", in: code), 3, "重試、全勤、兌換三處存檔")
        let paired = try NSRegularExpression(pattern: #"try modelContext\.save\(\)\s*StarEventRecorder\.shared\.commit\(\)"#)
        XCTAssertEqual(paired.numberOfMatches(in: code, range: NSRange(code.startIndex..., in: code)), 3,
                       "每一處存檔成功都緊接 StarEventRecorder.shared.commit()")

        // legacy 區塊自己不存檔、不兌換，全部交給共用的外殼與 redeemSelected。
        let legacy = codeOnly(try legacySection())
        XCTAssertFalse(legacy.contains("modelContext.save"))
        XCTAssertFalse(legacy.contains("PointsService."))
        XCTAssertTrue(legacy.contains("handleRewardTap(reward)"), "點卡走共用的 handleRewardTap")

        let flow = try slice(code, from: "private func redeemSelected() {", to: "private var legacyBody: some View {")
        for needle in ["PointsService.redeemReward(reward, for: child, in: modelContext)",
                       "StarEventRecorder.shared.commit()",
                       "StarEventRecorder.shared.discard()",
                       "if StarEventRecorder.shared.isRecording { modelContext.rollback() }",
                       "StarEventRecorder.shared.transactionFailed",
                       "saveError = StarEventRecorder.shared.lastFailure"] {
            XCTAssertTrue(flow.contains(needle), "redeemSelected 少了 \(needle)")
        }

        // 兩條 body 都掛同一個外殼；外殼的「兌換」按鈕呼叫傳進來的 redeem，而 RewardShopView 傳的是 redeemSelected。
        XCTAssertEqual(occurrences(of: ".modifier(chrome(historyTint:", in: code), 2, "legacy 與 styled 都掛 chrome")
        XCTAssertTrue(code.contains("redeem: redeemSelected"))
        let chrome = try slice(code, from: "private struct ShopChrome: ViewModifier {", to: "struct RewardCardView: View {")
        XCTAssertTrue(chrome.contains("Button(\"兌換\") { redeem() }"))
        XCTAssertTrue(chrome.contains("Button(\"重試\")"))
        XCTAssertTrue(chrome.contains("PointsService.checkDailyBonus(for: c, family: fam)"), "全勤加星在外殼，兩條路都有")
        XCTAssertTrue(chrome.contains("} else if StarEventRecorder.shared.transactionFailed {"))
        XCTAssertTrue(chrome.contains("RedemptionHistoryView(childFilter: child)"))
        XCTAssertTrue(chrome.contains(".foregroundStyle(historyTint)"))
    }

    // MARK: - 5. B／C 卡也擋重複申請（WP-D 補的缺口）

    /// WP-C 只擋了 1.16 塗鴉卡；B／C 的 `RewardCardView` 原本 `Button(action: onTap)` 永遠轉發、
    /// `handleRewardTap` 也不看 `isPending`，已申請的獎勵再點一次會開第二張兌換確認。
    /// 改法：兩種卡的 Button 走同一條 `forwardsTap` 規則，`handleRewardTap` 再擋第二道；畫面不動。
    func testStyledCardBlocksDuplicateRequestLikeLegacyCard() throws {
        XCTAssertFalse(RewardCardView.forwardsTap(isPending: true), "已申請：B／C 卡點了不轉發（擋重複申請）")
        XCTAssertTrue(RewardCardView.forwardsTap(isPending: false), "沒申請：點了照常轉發")
        for pending in [true, false] {
            XCTAssertEqual(LegacyRewardCardView.forwardsTap(isPending: pending),
                           RewardCardView.forwardsTap(isPending: pending), "兩種卡同一條規則")
        }

        let text = try source()
        let styledCard = codeOnly(try slice(text, from: "struct RewardCardView: View {", to: "struct LegacyRewardCardView: View {"))
        XCTAssertNotNil(styledCard.range(of: #"Button \{\s*if Self\.forwardsTap\(isPending: isPending\) \{ onTap\(\) \}"#,
                                         options: .regularExpression),
                        "B／C 卡的 Button 用 forwardsTap 擋")
        XCTAssertFalse(styledCard.contains("Button(action: onTap)"), "舊寫法永遠轉發")
        XCTAssertTrue(codeOnly(try legacyCardSection()).contains("RewardCardView.forwardsTap(isPending: isPending)"),
                      "1.16 卡委託同一條規則")

        // 第二道關：兩條路共用的 handleRewardTap 開頭就擋掉已申請的獎勵。
        let handler = try slice(codeOnly(text), from: "private func handleRewardTap(_ reward: Reward) {",
                                to: "private func redeemSelected() {")
        XCTAssertTrue(handler.hasPrefix("private func handleRewardTap(_ reward: Reward) {\n        guard !pendingRewardIDs.contains(reward.id) else { return }"),
                      "handleRewardTap 第一行就 guard 已申請")
        XCTAssertTrue(codeOnly(try styledSection()).contains("isPending: pendingRewardIDs.contains(reward.id)"),
                      "styled 呼叫端真的把已申請狀態餵進卡")
    }

    // MARK: - Helpers

    private func makeContainer() throws -> ModelContainer {
        let schema = Schema([
            Family.self, UserProfile.self, TaskTemplate.self,
            TaskAssignment.self, TaskInstance.self, Reward.self,
            RewardRedemption.self, StreakRecord.self, Achievement.self,
            LevelDefinition.self, GrowthRecord.self, PenaltyRecord.self,
            DiaryEntry.self,
            TravelTrip.self, TravelPlace.self, TravelPhoto.self,
        ])
        return try ModelContainer(for: schema,
                                  configurations: [ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)])
    }

    private func repoRoot() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func source() throws -> String {
        let url = repoRoot().appendingPathComponent("KidHabitTracker/Views/Child/RewardShopView.swift")
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            throw XCTSkip("讀不到原始碼 \(url.path)")
        }
        return text
    }

    private func legacySection() throws -> String {
        try slice(try source(), from: "// MARK: - 1.16 手繪塗鴉／經典簡約（legacyBody", to: "// MARK: - 兩條 body 共用的外殼")
    }

    private func styledSection() throws -> String {
        try slice(try source(), from: "private var styledBody: some View {", to: "// MARK: - 兩條 body 共用的流程")
    }

    private func legacyCardSection() throws -> String {
        try slice(try source(), from: "struct LegacyRewardCardView: View {", to: nil)
    }

    /// 去掉整行註解（`//`／`///` 開頭），只留程式碼。
    private func codeOnly(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
    }

    /// `start` 起（含）到下一個 `end`（不含）的文字；`end` 為 nil 就到檔尾。
    private func slice(_ text: String, from start: String, to end: String?) throws -> String {
        let s = try XCTUnwrap(text.range(of: start), "找不到「\(start)」")
        guard let end else { return String(text[s.lowerBound...]) }
        let e = try XCTUnwrap(text.range(of: end, range: s.upperBound..<text.endIndex), "找不到「\(end)」")
        return String(text[s.lowerBound..<e.lowerBound])
    }

    private func occurrences(of needle: String, in text: String) -> Int {
        text.components(separatedBy: needle).count - 1
    }
}
