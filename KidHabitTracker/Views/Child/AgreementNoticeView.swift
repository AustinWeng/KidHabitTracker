import SwiftUI
import SwiftData

// MARK: - 1.9 約定機制 — 小孩端告知元件
//
// 設計正本：agreement-page.html（第二排兩個 stage＋規格表前兩列）。
// 本檔集中三個小孩端告知元件與其本機防重複邏輯：
//   1. AgreementNoticeView   全螢幕扣星提示（「大聲版」，TodayView overlay）
//   2. TodayAgreementCard    今天頁的今日約定卡（進度卡下、任務清單上）
//   3. AgreementNoticeTracker「本機尚未提示過」帳本的純函數＋UserDefaults IO
// 另抽出 AgreementRedeemedStamp（「已賺回 ✓」旋轉貼紙章），與
// AgreementRecordCard（我的頁／家長記錄）共用。
// 純 UI＋本機狀態：不動 model schema、不動快照、不參與同步。

// MARK: - 值快照

/// 全螢幕提示顯示用的值快照 — notice 顯示期間記錄可能被跨裝置撤銷
/// （@Model 物件會被刪除），持值不持參照才不會踩已刪物件的 fault。
struct AgreementNoticeItem: Identifiable, Equatable {
    let id: UUID
    let reason: String
    let stars: Int
    let redeemed: Bool
    let makeupTitle: String
    let makeupInstanceId: UUID?
    /// 有補救任務且還沒賺回（notice 的主 CTA 依據）
    let pendingMakeup: Bool
    /// 完成補救可賺回的星星數
    let earnBackStars: Int

    init(record: PenaltyRecord) {
        id = record.id
        reason = record.reason
        stars = record.stars
        redeemed = record.statusEnum == .redeemed
        makeupTitle = record.makeupTitle
        makeupInstanceId = record.makeupInstanceId
        pendingMakeup = record.hasPendingMakeup
        earnBackStars = record.remainingStars
    }
}

// MARK: - 全螢幕扣星提示（大聲版）

/// 扣星提示的全螢幕 overlay — 結構比照 CelebrationView（TodayView 慣例），
/// 但語境是「認真的談話」不是慶祝：遮罩＝小孩盤 ink 壓暗（無煙火、無漸層），
/// 扣掉的星星半透明飄落（星星噴泉入帳的反向），中央 cream 格線紙卡由
/// 認真表情星寶（.thinking，不哭不怒）告知理由與 −N ⭐。
/// 有補救＝lime 鼓勵卡＋主 CTA「去做補救任務」；無補救＝「明天繼續加油！」。
/// 同日多筆未提示＝彙總「今天有 N 個約定」＋理由逐條小字。
/// Reduce Motion＝靜態淡入（不掛飄落層、卡片不做進場彈跳）。
struct AgreementNoticeView: View {
    let items: [AgreementNoticeItem]
    /// 主 CTA「去做補救任務」：呼叫端 dismiss 後捲動到今天頁該 🤝 補救卡
    var onGoMakeup: ((UUID) -> Void)? = nil
    let onDismiss: () -> Void

    @Environment(\.doodleTheme) private var theme
    /// 1.17 第 5 批（DESIGN_1.17_STYLES.md §3、§5.2）：深色遮罩保留（同慶祝頁），
    /// 中央卡 B／C 改一般卡片（沒有格線紙、墨框、黑色硬陰影），理由膠囊與鼓勵卡改
    /// 約定／通過色組；手繪塗鴉與 `.classic` 是 1.16 原樣。
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens
    @State private var cardShown = false

    private var reduceMotion: Bool { UIAccessibility.isReduceMotionEnabled }
    private var isStyled: Bool { !visualStyle.isLegacyLook }
    private var candy: Bool { visualStyle == .candy }
    private var totalStars: Int { items.reduce(0) { $0 + $1.stars } }
    private var pendingMakeups: [AgreementNoticeItem] { items.filter(\.pendingMakeup) }
    private var allRedeemed: Bool { items.allSatisfy(\.redeemed) }

    var body: some View {
        ZStack {
            // 遮罩：小孩盤 ink 壓暗 — 比照 CelebrationView 的全螢幕遮罩
            // 做法，但更沉穩（純色、無夜空漸層、無煙火）。
            theme.ink.opacity(0.92)
                .ignoresSafeArea()

            // 扣掉的星星「半透明飄落」＝噴泉入帳的反向（少量、緩慢、往下）
            if !reduceMotion {
                AgreementFallingStars()
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }

            noticeCard
                .padding(28)
                .scaleEffect(cardShown ? 1 : 0.92)
                .opacity(cardShown ? 1 : 0)
        }
        .transition(.opacity)
        .onAppear {
            if reduceMotion {
                // 靜態淡入：卡片直接就位，整層透明度交給 .transition
                cardShown = true
            } else {
                withAnimation(.spring(response: 0.4, dampingFraction: 0.75)) {
                    cardShown = true
                }
            }
            // 認真談話的觸覺：warning（煙火用 success，這裡刻意不同）
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
        }
    }

    // MARK: 中央卡（cream 格線紙、ink 邊、硬陰影）

    @ViewBuilder
    private var noticeCard: some View {
        if isStyled {
            styledNoticeCard
        } else {
            legacyNoticeCard
        }
    }

    // MARK: 1.17 B／C

    /// §1.3 `agreement` 色組（C 的扣星字 `#A0421A`、理由膠囊 `#FFF7E3`／`#FBE2A6`）。
    private static let storybookAgreementBg = Color(hex: "FFF7E3")
    private static let storybookAgreementBorder = Color(hex: "FBE2A6")
    private static let storybookDeduct = Color(hex: "A0421A")

    /// 扣星數字色：B 墨色（糖果貼紙一律墨字）、C 約定色組的暖紅。
    private var styledDeductInk: Color { candy ? tokens.ink : Self.storybookDeduct }

    private var styledNoticeCard: some View {
        VStack(spacing: 14) {
            MascotView(mood: .thinking, size: 64)

            Text(items.count > 1
                 ? String(localized: "今天有 \(items.count) 個約定")
                 : String(localized: "和爸媽有個約定"))
                .font(.styleDisplay(candy ? 24 : 22))
                .foregroundStyle(tokens.ink)
                .multilineTextAlignment(.center)

            if items.count == 1, let item = items.first {
                styledReasonChip(item.reason)
            } else {
                styledReasonList
            }

            HStack(spacing: 6) {
                Text("−\(totalStars)")
                    .font(.styleNumber(40))
                    .foregroundStyle(styledDeductInk)
                StyleStar(size: 30)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("扣 \(totalStars) 顆星"))

            styledEncouragement

            styledButtons
        }
        .padding(22)
        .frame(maxWidth: 340)
        .doodleCardStyle(cornerRadius: tokens.cardRadiusLg, shadowLarge: true)
    }

    /// 單筆理由：B 暖橘糖果膠囊＋白邊（§1.1 `orange`＝約定）、C 約定淡黃膠囊＋淡邊。
    private func styledReasonChip(_ reason: String) -> some View {
        Text(reason)
            .font(.styleTitle(candy ? 16 : 15))
            .foregroundStyle(tokens.ink)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16)
            .padding(.vertical, 7)
            .background(
                Capsule()
                    .fill(candy ? tokens.orange : Self.storybookAgreementBg)
                    .shadow(
                        color: candy ? (tokens.orange.candyShadowTint() ?? tokens.shadowTint).opacity(0.28) : .clear,
                        radius: 5, x: 0, y: 4
                    )
            )
            .overlay(
                Capsule().strokeBorder(
                    candy ? Color.white : Self.storybookAgreementBorder,
                    lineWidth: candy ? 3 : 1.5
                )
            )
    }

    /// 多筆理由：逐條淡底膠囊（B 天空藍、C 約定淡黃），各自的扣星數。
    private var styledReasonList: some View {
        VStack(spacing: 6) {
            ForEach(items) { item in
                HStack(spacing: 8) {
                    Text(item.reason)
                        .font(.styleBody(candy ? 14 : 13.5))
                        .foregroundStyle(tokens.ink)
                    Spacer(minLength: 12)
                    HStack(spacing: 3) {
                        Text("−\(item.stars)")
                            .font(.styleNumber(15))
                            .foregroundStyle(styledDeductInk)
                        StyleStar(size: 12)
                    }
                    .fixedSize()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Capsule().fill(candy ? tokens.bg : Self.storybookAgreementBg))
                .overlay(
                    Capsule().strokeBorder(
                        candy ? Color.clear : Self.storybookAgreementBorder,
                        lineWidth: 1.5
                    )
                )
            }
        }
    }

    /// 鼓勵卡：通過色組（B `#9BE38F`＋墨字、C `#E2F7F1`＋`#0E7C66`＋淡綠邊）。
    @ViewBuilder
    private var styledEncouragement: some View {
        if !pendingMakeups.isEmpty {
            styledPositiveCard {
                if pendingMakeups.count == 1, let makeup = pendingMakeups.first {
                    Text("🌱 別難過！做「\(makeup.makeupTitle)」\n可以把星星賺回來 +\(makeup.earnBackStars) ⭐")
                } else {
                    VStack(spacing: 3) {
                        Text("🌱 別難過！做補救任務把星星賺回來：")
                        ForEach(pendingMakeups) { makeup in
                            Text("「\(makeup.makeupTitle)」 +\(makeup.earnBackStars) ⭐")
                        }
                    }
                }
            }
        } else if allRedeemed {
            styledPositiveCard {
                Text("⭐ 星星已經賺回來啦，你做到了！")
            }
        } else {
            Text("明天繼續加油！")
                .font(.styleBody(candy ? 16 : 15))
                .foregroundStyle(tokens.inkSoft)
        }
    }

    private func styledPositiveCard(@ViewBuilder content: () -> some View) -> some View {
        let face = tokens.positiveFace
        let shape = RoundedRectangle(cornerRadius: tokens.tileRadius, style: .continuous)
        return content()
            .font(.styleBody(candy ? 15 : 14))
            .foregroundStyle(face.text)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
            .background(shape.fill(face.fill))
            .overlay(shape.strokeBorder(candy ? Color.clear : face.border, lineWidth: 1.5))
    }

    @ViewBuilder
    private var styledButtons: some View {
        if let firstMakeupId = pendingMakeups.first?.makeupInstanceId {
            VStack(spacing: 8) {
                Button("去做補救任務") {
                    if let onGoMakeup {
                        onGoMakeup(firstMakeupId)
                    } else {
                        onDismiss()
                    }
                }
                .buttonStyle(.doodle(.darkInk, fullWidth: true))

                Button {
                    onDismiss()
                } label: {
                    Text("我知道了")
                        .font(.styleBody(candy ? 15 : 14))
                        .foregroundStyle(tokens.inkSoft)
                        .styleHitArea(12)
                }
                .buttonStyle(.plain)
            }
        } else {
            Button("我知道了") { onDismiss() }
                .buttonStyle(.doodle(.primary, fullWidth: true))
        }
    }

    // MARK: 1.16 原樣

    private var legacyNoticeCard: some View {
        VStack(spacing: 14) {
            MascotView(mood: .thinking, size: 64)

            Text(items.count > 1
                 ? String(localized: "今天有 \(items.count) 個約定")
                 : String(localized: "和爸媽有個約定"))
                .font(.doodleDisplay(24))
                .foregroundStyle(theme.ink)

            if items.count == 1, let item = items.first {
                reasonChip(item.reason)
            } else {
                reasonList
            }

            HStack(spacing: 6) {
                Text("−\(totalStars)")
                    .font(.doodleDisplay(38))
                    .foregroundStyle(AgreementSheetView.deductionWarm)
                Image(systemName: "star.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(theme.starIcon)
            }

            encouragement

            buttons
        }
        .padding(22)
        .frame(maxWidth: 340)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(theme.paper)
                RuledPaperBackground(spacing: 22)
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(theme.ink, lineWidth: 3)
        )
        .background(
            // 深色遮罩上的硬陰影用黑（設計稿 rgba(0,0,0,.35)）— ink 會隱形
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color.black.opacity(0.35))
                .offset(x: 3, y: 5)
        )
    }

    /// 單筆版理由 chip（白底 ink 邊膠囊，同家長 sheet 的 chip 語彙）
    private func reasonChip(_ reason: String) -> some View {
        Text(reason)
            .font(.doodleHandwrite(15))
            .foregroundStyle(theme.ink)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(Capsule().fill(.white))
            .overlay(Capsule().stroke(theme.ink, lineWidth: 2.5))
            .background(Capsule().fill(theme.ink).offset(x: 2, y: 2))
    }

    /// 彙總版理由列表（逐條小字：理由＋各自扣星）
    private var reasonList: some View {
        VStack(spacing: 6) {
            ForEach(items) { item in
                HStack(spacing: 8) {
                    Text(item.reason)
                        .font(.doodleBody(14))
                        .foregroundStyle(theme.ink)
                    Spacer(minLength: 12)
                    HStack(spacing: 2) {
                        Text("−\(item.stars)")
                            .font(.doodleDisplay(15))
                            .foregroundStyle(AgreementSheetView.deductionWarm)
                        Image(systemName: "star.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(theme.starIcon)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Capsule().fill(.white.opacity(0.85)))
                .overlay(Capsule().stroke(theme.ink.opacity(0.45), lineWidth: 1.5))
            }
        }
    }

    /// lime 鼓勵卡（有補救）／收尾文案（無補救、或已全數賺回）
    @ViewBuilder
    private var encouragement: some View {
        if !pendingMakeups.isEmpty {
            limeCard {
                if pendingMakeups.count == 1, let makeup = pendingMakeups.first {
                    Text("🌱 別難過！做「\(makeup.makeupTitle)」\n可以把星星賺回來 +\(makeup.earnBackStars) ⭐")
                } else {
                    VStack(spacing: 3) {
                        Text("🌱 別難過！做補救任務把星星賺回來：")
                        ForEach(pendingMakeups) { makeup in
                            Text("「\(makeup.makeupTitle)」 +\(makeup.earnBackStars) ⭐")
                        }
                    }
                }
            }
        } else if allRedeemed {
            // 已賺回但還沒看過的告知：事實照講，語氣給肯定
            limeCard {
                Text("⭐ 星星已經賺回來啦，你做到了！")
            }
        } else {
            Text("明天繼續加油！")
                .font(.doodleHandwrite(16))
                .foregroundStyle(theme.inkSoft)
        }
    }

    private func limeCard(@ViewBuilder content: () -> some View) -> some View {
        content()
            .font(.doodleHandwrite(15))
            .foregroundStyle(Color(hex: "3D5226"))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(theme.lime))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(theme.ink, lineWidth: 2.5))
    }

    @ViewBuilder
    private var buttons: some View {
        if let firstMakeupId = pendingMakeups.first?.makeupInstanceId {
            VStack(spacing: 12) {
                Button("去做補救任務") {
                    if let onGoMakeup {
                        onGoMakeup(firstMakeupId)
                    } else {
                        onDismiss()
                    }
                }
                .buttonStyle(.doodle(.darkInk, fullWidth: true))

                Button("我知道了") { onDismiss() }
                    .font(.doodleHandwrite(15))
                    .foregroundStyle(theme.inkSoft)
                    .buttonStyle(.plain)
            }
        } else {
            Button("我知道了") { onDismiss() }
                .buttonStyle(.doodle(.primary, fullWidth: true))
        }
    }
}

// MARK: - 扣掉的星星半透明飄落

/// 星星噴泉入帳的「反向」：少量（5 顆）半透明金星從畫面頂緩慢飄落、
/// 旋轉、淡出 — TimelineView + Canvas 慣例（同 CelebrationEffects），
/// keyframes 對齊設計稿 falldown（12% → 0.55、70% → 0.35、100% → 0；
/// opacity 上限 0.55＝噴泉半透明金星的既有語彙：這些星星已經離開了）。
/// 呼叫端在 Reduce Motion 時不掛此層。
struct AgreementFallingStars: View {
    @Environment(\.doodleTheme) private var theme
    /// 1.17 B／C：星星用 §1.5 的星星色（B 黃＋墨色細框、C 同色圓角填描）。
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens
    @State private var startDate = Date()

    private static let count = 5
    /// 設計稿 falldown 的透明度 keyframes
    private static let opacityCurve: [(Double, Double)] = [
        (0.00, 0.0), (0.12, 0.55), (0.70, 0.35), (1.00, 0.0),
    ]

    var body: some View {
        let fill = visualStyle.isLegacyLook ? theme.gold : tokens.starFill
        let stroke = visualStyle.isLegacyLook ? theme.ink : tokens.starStroke
        return TimelineView(.animation) { timeline in
            Canvas { ctx, size in
                let t = timeline.date.timeIntervalSince(startDate)
                for i in 0..<Self.count {
                    let h1 = CelebrationFX.hash(i, 51)
                    let h2 = CelebrationFX.hash(i, 67)
                    let duration = 3.3 + h1 * 0.9          // 各顆錯拍
                    let delay = Double(i) * 0.7            // 依序入場
                    guard t >= delay else { continue }
                    let p = ((t - delay).truncatingRemainder(dividingBy: duration)) / duration
                    let opacity = CelebrationFX.piecewise(p, Self.opacityCurve)
                    guard opacity > 0.01 else { continue }

                    let x = size.width * CGFloat(0.10 + 0.80 * h2)
                    let y = CGFloat(-30) + CGFloat(p) * size.height * 0.82
                    let s = CGFloat(16 + h1 * 8)
                    let spin = (i.isMultiple(of: 2) ? 1.0 : -1.0) * 200 * p

                    var pctx = ctx
                    pctx.translateBy(x: x, y: y)
                    pctx.rotate(by: .degrees(spin))
                    pctx.opacity = opacity
                    let rect = CGRect(x: -s / 2, y: -s / 2, width: s, height: s)
                    let path = StarShape(points: 5, innerRatio: 0.45).path(in: rect)
                    pctx.fill(path, with: .color(fill))
                    pctx.stroke(path, with: .color(stroke),
                                style: StrokeStyle(lineWidth: 1.7, lineJoin: .round))
                }
            }
        }
    }
}

// MARK: - 「已賺回 ✓」旋轉貼紙章（共用）

/// agreement-page.html 的 .stamp — AgreementRecordCard（我的頁／家長
/// 記錄）與 TodayAgreementCard（今天頁）共用；偏移由呼叫端自下。
///
/// 1.17（DESIGN_1.17_STYLES.md §5.2「全畫面不得有墨色硬陰影、旋轉、半透明」）：
/// B／C 改成不旋轉的實心狀態膠囊（白底＋綠字＋勾勾圖示，B 無框、C 1.5pt 淡綠框），
/// 由呼叫端排進卡內而非懸在卡框外；classic 維持 1.16 的旋轉貼紙章。
struct AgreementRedeemedStamp: View {
    @Environment(\.visualStyle) private var visualStyle

    /// B 的深綠（＝`doneCheck`）與 C 的綠（＝TodayAgreementCard 已補救字色）。
    static let candyInk = Color(hex: "1F7A3A")
    static let storybookInk = Color(hex: "0E7C66")
    static let storybookTintBg = Color(hex: "E2F7F1")
    static let storybookTintBorder = Color(hex: "BDEBDD")

    var body: some View {
        switch visualStyle {
        case .candy, .storybook: styledBody
        case .classic, .doodle: legacyBody
        }
    }

    // MARK: 1.17 B／C

    private var styledBody: some View {
        let candy = visualStyle == .candy
        return HStack(spacing: 4) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: candy ? 13 : 12, weight: .bold))
            Text("已賺回")
                .font(.styleTitle(candy ? 13.5 : 13))
        }
        .foregroundStyle(candy ? Self.candyInk : Self.storybookInk)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(Capsule().fill(.white))
        .overlay(
            Capsule().strokeBorder(
                candy ? Color.clear : Self.storybookTintBorder,
                lineWidth: 1.5
            )
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("已賺回"))
    }

    // MARK: 1.16 原樣

    private var legacyBody: some View {
        Text("已賺回 ✓")
            .font(.doodleHandwrite(13))
            .foregroundStyle(Color(hex: "4C8A4C"))
            .padding(.horizontal, 10)
            .padding(.vertical, 3)
            .background(Capsule().fill(.white))
            .overlay(Capsule().stroke(Color(hex: "4C8A4C"), lineWidth: 2.5))
            .rotationEffect(.degrees(6))
    }
}

// MARK: - 今日約定卡（今天頁）

/// 今天頁的「今日約定卡」— 進度卡下方、任務清單上方，只顯示「當日建立」
/// 的約定（隔日自動消失，由呼叫端 filter；不做已讀狀態）。
/// active＝暖橘描邊（刻意不用紅）；redeemed（當日）＝變綠＋「已賺回 ✓」章。
/// 點卡＝切到「我的」tab 並捲至約定記錄區；撤銷後隨 @Query 即時消失。
struct TodayAgreementCard: View {
    let record: PenaltyRecord
    let onTap: () -> Void

    @Environment(\.doodleTheme) private var theme
    /// 1.17（DESIGN_1.17_STYLES.md §3.1「TodayAgreementCard」）：拿掉墨色硬陰影、
    /// 2.5pt 框與 −0.4° 旋轉；B＝`#FFC98A` 填色＋4pt 白邊＋白色扣星膠囊，
    /// C＝`agreement` 色組（`#FFF7E3`／`#FBE2A6`／`#6B5A3A`／`#A0421A`）＋白色圓形圖示。
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    private var redeemed: Bool { record.statusEnum == .redeemed }

    // 設計稿色票：暖橘態固定暖橘（不吃盤色、不用紅），綠態同章的綠
    private static let warmBg = Color(hex: "FFF3E4")
    private static let warmBorder = Color(hex: "C77B3F")
    private static let warmInk = Color(hex: "8A5220")
    private static let doneBorder = Color(hex: "4C8A4C")
    private static let doneInk = Color(hex: "3D5226")

    // C 清爽繪本的約定色組（§1.3 `agreement`）
    private static let storybookBg = Color(hex: "FFF7E3")
    private static let storybookBorder = Color(hex: "FBE2A6")
    private static let storybookSub = Color(hex: "6B5A3A")
    private static let storybookDeduct = Color(hex: "A0421A")
    private static let storybookDoneBg = Color(hex: "E2F7F1")
    private static let storybookDoneInk = Color(hex: "0E7C66")

    var body: some View {
        switch visualStyle {
        case .candy, .storybook: styledBody
        case .classic, .doodle: legacyBody
        }
    }

    // MARK: 1.17 B／C

    private var styledBody: some View {
        Button(action: onTap) {
            HStack(alignment: .center, spacing: 12) {
                Text("🤝")
                    .font(.system(size: visualStyle == .candy ? 20 : 18))
                    .frame(
                        width: visualStyle == .candy ? 28 : 38,
                        height: visualStyle == .candy ? 28 : 38
                    )
                    .background(
                        Circle().fill(visualStyle == .candy ? Color.clear : tokens.surface)
                    )

                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("和爸媽的約定：\(record.reason)")
                            .font(.styleTitle(visualStyle == .candy ? 15 : 14))
                            .foregroundStyle(styledTitleColor)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 6)
                        styledDeduction
                    }
                    if redeemed {
                        Text("補救完成，星星已加回")
                            .font(.styleBody(visualStyle == .candy ? 14 : 12.5))
                            .foregroundStyle(styledSubColor)
                    } else if record.makeupInstanceId != nil {
                        Text("做「\(record.makeupTitle)」把星星賺回來 ↓")
                            .font(.styleBody(visualStyle == .candy ? 14 : 12.5))
                            .foregroundStyle(styledSubColor)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .doodleCardStyle(
                background: styledFill,
                cornerRadius: tokens.bannerRadius,
                border: visualStyle == .candy ? nil : styledBorder,
                flat: visualStyle == .storybook
            )
        }
        .buttonStyle(.plain)
        .accessibilityHint("查看「我的」頁的約定記錄")
    }

    /// 扣的星數：B 放在白色膠囊裡（暖橘底上仍清楚），C 用 `#A0421A` 直接寫。
    private var styledDeduction: some View {
        HStack(spacing: 3) {
            Text("−\(record.stars)")
                .font(.styleNumber(15))
                .foregroundStyle(visualStyle == .candy ? tokens.ink : Self.storybookDeduct)
            StyleStar(size: 13)
        }
        .padding(.horizontal, visualStyle == .candy ? 9 : 0)
        .padding(.vertical, visualStyle == .candy ? 2 : 0)
        .background(
            Capsule().fill(visualStyle == .candy ? tokens.surface : Color.clear)
        )
        .fixedSize()
        .accessibilityElement()
        .accessibilityLabel(Text("扣 \(record.stars) 顆星"))
    }

    private var styledFill: Color {
        switch visualStyle {
        case .candy:     return redeemed ? tokens.doneFill : tokens.orange
        case .storybook: return redeemed ? Self.storybookDoneBg : Self.storybookBg
        case .classic, .doodle: return Self.warmBg
        }
    }

    private var styledBorder: Color {
        redeemed ? Color(hex: "BDEBDD") : Self.storybookBorder
    }

    private var styledTitleColor: Color {
        // B 的糖果色底一律墨色字；C 的標題用墨色，已補救時用綠字。
        if visualStyle == .candy { return tokens.ink }
        return redeemed ? Self.storybookDoneInk : tokens.ink
    }

    private var styledSubColor: Color {
        if visualStyle == .candy { return tokens.ink }
        return redeemed ? Self.storybookDoneInk : Self.storybookSub
    }

    // MARK: 1.16 原樣

    private var legacyBody: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("🤝 和爸媽的約定：\(record.reason)")
                        .font(.doodleHandwrite(15))
                        .foregroundStyle(redeemed ? Self.doneInk : Self.warmInk)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 8)
                    HStack(spacing: 2) {
                        Text("−\(record.stars)")
                            .font(.doodleDisplay(16))
                            .foregroundStyle(AgreementSheetView.deductionWarm)
                        Image(systemName: "star.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(theme.starIcon)
                    }
                }
                if redeemed {
                    Text("補救完成，星星已加回")
                        .font(.doodleBody(12.5))
                        .foregroundStyle(Self.doneInk)
                } else if record.makeupInstanceId != nil {
                    Text("做「\(record.makeupTitle)」把星星賺回來 ↓")
                        .font(.doodleBody(12.5))
                        .foregroundStyle(Self.warmInk)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(redeemed ? theme.lime.opacity(0.55) : Self.warmBg)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(redeemed ? Self.doneBorder : Self.warmBorder, lineWidth: 2.5)
            )
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill((redeemed ? Self.doneBorder : Self.warmBorder).opacity(0.45))
                    .offset(x: 2, y: 3)
            )
            .overlay(alignment: .topTrailing) {
                if redeemed {
                    AgreementRedeemedStamp()
                        .offset(x: 4, y: -10)
                }
            }
            .rotationEffect(.degrees(-0.4))
        }
        .buttonStyle(.plain)
        .accessibilityHint("查看「我的」頁的約定記錄")
    }
}

// MARK: - 本機「已提示」帳本（防重複）

/// UserDefaults 帳本的值格式：單一 key 只存「某一天」的已提示 ids，
/// 跨日整包重置 — key 與內容都不會無限累積。
struct AgreementNoticeLedger: Codable, Equatable {
    /// yyyyMMdd（本機時區）
    var date: String
    var ids: [UUID]
}

/// 「本機尚未提示過」的判定與標記 — 全部純函數（單元測試直測），
/// UserDefaults IO 另列。本機、不同步：比照煙火 fireworksCelebratedDate
/// 慣例，每台裝置各自告知一次。
enum AgreementNoticeTracker {

    /// per-child 單一 key（防無限累積：ids 只存當天、跨日重置）
    static func storageKey(childId: UUID) -> String {
        "agreementNoticeState-\(childId.uuidString)"
    }

    /// 「當日」簽名（同 TodayView 煙火防重複的日期格式）
    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd"
        f.calendar = Calendar.current
        f.timeZone = .current
        return f
    }()

    static func dayString(for date: Date = Date()) -> String {
        dayFormatter.string(from: date)
    }

    /// 「當日建立」filter — 今日約定卡與扣星提示共用的口徑。
    static func isCreatedToday(
        _ createdAt: Date, now: Date = Date(), calendar: Calendar = .current
    ) -> Bool {
        calendar.isDate(createdAt, inSameDayAs: now)
    }

    /// 尚未提示過的 ids（保持輸入順序）。
    /// 帳本不存在或日期不是今天＝全部未提示（跨日重置）。
    static func unnotifiedIds(
        todaysRecordIds: [UUID], ledger: AgreementNoticeLedger?, today: String
    ) -> [UUID] {
        guard let ledger, ledger.date == today else { return todaysRecordIds }
        let seen = Set(ledger.ids)
        return todaysRecordIds.filter { !seen.contains($0) }
    }

    /// 把 ids 標為已提示：同日＝聯集去重；跨日＝丟掉舊帳本整包重建
    /// （舊 ids 不留、不累積）。
    static func marking(
        ids: [UUID], into ledger: AgreementNoticeLedger?, today: String
    ) -> AgreementNoticeLedger {
        guard let ledger, ledger.date == today else {
            return AgreementNoticeLedger(date: today, ids: ids)
        }
        var merged = ledger.ids
        for id in ids where !merged.contains(id) {
            merged.append(id)
        }
        return AgreementNoticeLedger(date: today, ids: merged)
    }

    // MARK: UserDefaults IO

    static func loadLedger(
        childId: UUID, defaults: UserDefaults = .standard
    ) -> AgreementNoticeLedger? {
        guard let data = defaults.data(forKey: storageKey(childId: childId)) else { return nil }
        return try? JSONDecoder().decode(AgreementNoticeLedger.self, from: data)
    }

    static func save(
        _ ledger: AgreementNoticeLedger, childId: UUID,
        defaults: UserDefaults = .standard
    ) {
        guard let data = try? JSONEncoder().encode(ledger) else { return }
        defaults.set(data, forKey: storageKey(childId: childId))
    }
}

// MARK: - Previews

#Preview("扣星提示・有補救") {
    AgreementNoticeView(
        items: [
            AgreementNoticeItem(record: {
                let r = PenaltyRecord(
                    child: nil, reason: "沒收拾玩具", stars: 2,
                    makeupInstanceId: UUID(), makeupTitle: "幫忙擦桌子"
                )
                return r
            }()),
        ],
        onGoMakeup: { _ in },
        onDismiss: {}
    )
}

#Preview("扣星提示・無補救") {
    AgreementNoticeView(
        items: [
            AgreementNoticeItem(record: PenaltyRecord(
                child: nil, reason: "動手推人", stars: 1
            )),
        ],
        onDismiss: {}
    )
}
