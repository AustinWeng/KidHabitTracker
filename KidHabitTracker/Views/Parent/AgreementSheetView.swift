import SwiftUI
import SwiftData

// MARK: - Agreement sheet (1.9 約定機制 — 家長端)
//
// Design source: agreement-page.html (ds/screens). The sheet is presented
// from the dashboard's agreement card and is themed with the RECORDED
// child's palette (the caller injects \.doodleTheme for that child), so
// chip selection / scribble underline / CTA / makeup accents all follow the
// kid's personal colors. Two tabs: 記約定 (new record) and 記錄 (history +
// revoke). Style-aware throughout (doodle / classic via parentUIStyle).

struct AgreementSheetView: View {
    let child: UserProfile

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    // 1.17.0 (1)：表單的卡片拆成檔案下方的 struct 子 View 後，父層 body 不再直接讀 `theme`。
    // 照舊宣告：主題色切換時，這張 sheet 本身和拆之前同一個時機重畫。
    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var parentStyle
    /// 1.17 第 5 批：B／C 的「＋ 自己寫」、步進鈕與扣星數字（§3、§5.2）；經典簡約兩條路不動。
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens
    @Query private var families: [Family]
    @Query private var allProfiles: [UserProfile]

    private var isStyled: Bool { parentStyle != .classic && !visualStyle.isLegacyLook }

    /// 扣星數字：B 墨色（糖果貼紙一律墨字）、C 約定色組的暖紅 `#A0421A`（§1.3）；
    /// 經典簡約兩條路維持 1.16 的暖橘。
    private var deductionInk: Color {
        guard isStyled else { return Self.deductionWarm }
        return visualStyle == .candy ? tokens.ink : Color(hex: "A0421A")
    }

    // MARK: Form state

    /// 0 = 記約定, 1 = 記錄
    @State private var tab = 0
    @State private var selectedReason: String?
    @State private var customReason = ""
    @State private var useCustomReason = false
    @FocusState private var customReasonFocused: Bool
    @State private var starsToDeduct = 1
    @State private var makeupEnabled = true
    @State private var makeupTitle = String(localized: "幫忙做家事")
    @State private var makeupPoints = 1
    /// Once the parent adjusts the earn-back stepper by hand it stops
    /// following the deduction amount.
    @State private var makeupPointsCustomized = false
    @State private var saveError: String?

    /// Reason chip templates (agreement-page.html). Localized at display
    /// time; the picked chip is snapshotted into PenaltyRecord.reason in the
    /// current UI language (1.10 預期行為).
    private static var reasonTemplates: [String] {
        [
            String(localized: "沒收拾玩具"),
            String(localized: "動手推人"),
            String(localized: "說謊"),
            String(localized: "賴皮拖延")
        ]
    }

    /// The deduction warm accent from the design card (starval/neg color).
    static let deductionWarm = Color(hex: "C77B3F")

    private var family: Family? { families.primary }

    /// Stars still deductible today under the family cap (Int.max = no cap).
    private var remainingAllowance: Int {
        guard let family else { return .max }
        return PointsService.remainingPenaltyAllowanceToday(for: family)
    }

    /// 標頭「今日已扣 N / 上限」的 N（只在有每日上限時才讀，和拆成 struct 之前一樣）。
    /// 在父層算好傳下去：每次父層重畫都重新讀今天的日期與記錄，時機和拆之前相同。
    private var todaysPenaltyTotal: Int {
        guard let family, family.dailyPenaltyCapEnabled else { return 0 }
        return PointsService.todaysPenaltyTotal(for: family)
    }

    private var capLocked: Bool { remainingAllowance <= 0 }

    private var maxDeductible: Int {
        capLocked ? 0 : min(20, remainingAllowance)
    }

    private var finalReason: String {
        useCustomReason ? customReason.trimmingCharacters(in: .whitespacesAndNewlines)
                        : (selectedReason ?? "")
    }

    private var canRecord: Bool {
        !finalReason.isEmpty
    }

    var body: some View {
        NavigationStack {
            ZStack {
                DoodlePaperBackground()
                ScrollView {
                    // 1.17.0 (1) 真機主執行緒堆疊溢位（Debug、512 KB 堆疊在這個 VStack 的 closure 溢位）：
                    // 「記約定」表單以前是 `some View` 計算屬性（裡面再疊標頭、三張卡與原因貼紙），整張表單的
                    // view 值與型別都攤進這個 closure，外面 ScrollView／ZStack 與它們的修飾子又各存一份。
                    // 現在是 `AgreementNewForm` struct，這裡只放它的輸入值（Binding／let／closure），
                    // 表單內容等 SwiftUI 另外呼叫各自的 `body` 才產生。新增區塊也要寫成 struct——
                    // `@ViewBuilder` 函式或 `some View` 計算屬性的型別一樣會攤進來。
                    VStack(alignment: .leading, spacing: 16) {
                        DoodleSegmentedPicker(
                            options: [
                                (0, String(localized: "記約定")),
                                (1, String(localized: "約定記錄"))
                            ],
                            selection: $tab
                        )
                        if tab == 0 {
                            AgreementNewForm(
                                child: child,
                                family: family,
                                todaysPenaltyTotal: todaysPenaltyTotal,
                                reasonTemplates: Self.reasonTemplates,
                                selectedReason: $selectedReason,
                                customReason: $customReason,
                                useCustomReason: $useCustomReason,
                                customReasonFocused: $customReasonFocused,
                                starsToDeduct: $starsToDeduct,
                                capLocked: capLocked,
                                maxDeductible: maxDeductible,
                                deductionInk: deductionInk,
                                makeupEnabled: $makeupEnabled,
                                makeupTitle: $makeupTitle,
                                makeupPoints: $makeupPoints,
                                makeupPointsCustomized: $makeupPointsCustomized,
                                previewEarnBack: previewEarnBack,
                                canRecord: canRecord,
                                onDeductionChanged: { syncMakeupPoints() },
                                onRecord: { record() }
                            )
                        } else {
                            AgreementHistoryView(child: child)
                        }
                    }
                    .padding(20)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .parentToolbarBackground()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    DoodleNavCircleButton(systemName: "xmark", accessibility: String(localized: "關閉")) {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .principal) {
                    Text("約定 🤝")
                        .parentFont(.doodleTitle(20))
                        .parentInk()
                }
            }
            .alert("儲存失敗", isPresented: Binding(
                get: { saveError != nil },
                set: { if !$0 { saveError = nil } }
            )) {
                Button("確定", role: .cancel) { saveError = nil }
            } message: {
                Text("儲存資料時發生錯誤，請重試。")
            }
            .onAppear {
                // Cap already reached → the stepper opens locked at 0
                // (recording the behaviour + assigning makeup stays allowed).
                starsToDeduct = min(1, maxDeductible)
                makeupPoints = max(1, starsToDeduct)
            }
        }
    }

    // MARK: - New agreement form（畫面在檔案下方的 struct；這裡留狀態計算）

    /// Earn-back follows the deduction amount until customized by hand.
    private func syncMakeupPoints() {
        if !makeupPointsCustomized {
            makeupPoints = max(1, starsToDeduct)
        }
    }

    /// What the deduction will actually be, given the cap and the child's
    /// balance (applyPenalty floors at 0). Drives the earn-back preview so
    /// the sheet promises the same number the makeup task will carry.
    private var expectedDeduction: Int {
        min(starsToDeduct, remainingAllowance, max(0, child.currentStars))
    }

    private var previewEarnBack: Int {
        Self.makeupEarnBack(requested: makeupPoints, actualDeduction: expectedDeduction)
    }

    /// Stars a makeup task may promise (1.13): never more than what was
    /// actually deducted — a promise the record can't honour would show
    /// ⭐⭐⭐ on the child's card and pay back 0. Returns 0 (= no makeup task)
    /// when nothing was deducted. Pure so it is unit-testable.
    static func makeupEarnBack(requested: Int, actualDeduction: Int) -> Int {
        max(0, min(requested, actualDeduction))
    }

    // MARK: - Record action

    private func record() {
        guard canRecord, let family else { return }
        // Re-clamp against the cap at commit time — another parent may have
        // recorded an agreement while this sheet was open.
        let requested = min(starsToDeduct, PointsService.remainingPenaltyAllowanceToday(for: family))
        // 1.17（§4.2）：先決定 PenaltyRecord 的 id，事件的 src（`pen:<id>:apply`）
        // 才能和實體 id 一致；之後的補救與撤銷才對得回同一筆約定。
        let recordId = UUID()
        let actual = PointsService.applyPenalty(child: child, stars: max(0, requested), recordId: recordId)
        guard !StarEventRecorder.shared.transactionFailed else {
            // 寫入失敗＝星星沒扣，這裡連記錄都不建立，不留半套資料。
            StarEventRecorder.shared.discard()
            modelContext.rollback()
            saveError = StarEventRecorder.shared.lastFailure
            return
        }
        let record = PenaltyRecord(child: child, reason: finalReason, stars: actual)
        record.id = recordId
        // 1.13：補救星數 clamp 到實扣；實扣 0 就不建立補救任務（今天頁卡、
        // 審核列、約定卡三處才會是同一個數字）。
        let earnBack = Self.makeupEarnBack(requested: makeupPoints, actualDeduction: actual)
        if makeupEnabled, earnBack > 0 {
            let title = makeupTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            let instance = TaskInstance(
                makeupFor: child,
                title: title.isEmpty ? String(localized: "補救任務") : title,
                pointValue: earnBack,
                date: Date().startOfDay
            )
            modelContext.insert(instance)
            record.makeupInstanceId = instance.id
            record.makeupTitle = instance.makeupTitle
        }
        modelContext.insert(record)
        do {
            try modelContext.save()
            StarEventRecorder.shared.commit()
        } catch {
            StarEventRecorder.shared.discard()
            // 1.16 這裡本來就會 return，只有 rollback 是 1.17 新加的：開關關閉時不回捲。
            if StarEventRecorder.shared.isRecording { modelContext.rollback() }
            saveError = error.localizedDescription
            return
        }
        CloudKitSyncService.shared.sync(family: family, profiles: allProfiles, context: modelContext)
        dismiss()
    }
}

// MARK: - 「記約定」表單的區塊（1.17.0 (1)：從 AgreementSheetView 的計算屬性拆成 struct 子 View）
//
// 真機主執行緒只有 1 MB。以前表單、標頭、三張卡與原因貼紙都是 `some View` 計算屬性／函式，
// sheet 的 VStack closure 要把整張表單的完整 view 值放在自己的堆疊上，型別也深到 Swift runtime
// 第一次實例化時遞迴很多層（Debug、512 KB 堆疊在 body 第四層 closure 溢位）。拆成 nominal struct
// 後，外層只存這些 struct 的輸入值（幾個 let／Binding／closure），內容等 SwiftUI 另外呼叫各自的
// `body` 時才在另一個 frame 產生。狀態（@State／@FocusState）、`capLocked` 之類的計算屬性和
// `record()`／`syncMakeupPoints()` 都留在 `AgreementSheetView`。
// 畫面逐像素照舊：view 程式碼原樣搬過來，只把讀父層狀態的地方改成輸入值。

/// 「記約定」分頁：標頭、原因卡、扣星卡、補救卡、記錄按鈕與底部說明。
private struct AgreementNewForm: View {
    let child: UserProfile
    /// 父層的 `families.first`。
    let family: Family?
    /// 父層的 `todaysPenaltyTotal`（標頭「今日已扣 N」）。
    let todaysPenaltyTotal: Int
    /// 父層的 `reasonTemplates`（顯示當下的語言）。
    let reasonTemplates: [String]
    @Binding var selectedReason: String?
    @Binding var customReason: String
    @Binding var useCustomReason: Bool
    @FocusState.Binding var customReasonFocused: Bool
    @Binding var starsToDeduct: Int
    /// 父層的 `capLocked`（今天已達每日扣星上限）。
    let capLocked: Bool
    /// 父層的 `maxDeductible`。
    let maxDeductible: Int
    /// 父層的 `deductionInk`（扣星數字的顏色）。
    let deductionInk: Color
    @Binding var makeupEnabled: Bool
    @Binding var makeupTitle: String
    @Binding var makeupPoints: Int
    @Binding var makeupPointsCustomized: Bool
    /// 父層的 `previewEarnBack`（clamp 到預計實扣後的賺回星數）。
    let previewEarnBack: Int
    /// 父層的 `canRecord`（原因已選或已寫）。
    let canRecord: Bool
    /// 扣星步進鈕改了數字之後：父層的 `syncMakeupPoints()`。
    let onDeductionChanged: () -> Void
    /// 「記錄這個約定」：父層的 `record()`。
    let onRecord: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            AgreementFormHeader(child: child, family: family, todaysPenaltyTotal: todaysPenaltyTotal)
            AgreementReasonCard(
                reasonTemplates: reasonTemplates,
                selectedReason: $selectedReason,
                customReason: $customReason,
                useCustomReason: $useCustomReason,
                customReasonFocused: $customReasonFocused
            )
            AgreementDeductionCard(
                starsToDeduct: $starsToDeduct,
                capLocked: capLocked,
                maxDeductible: maxDeductible,
                deductionInk: deductionInk,
                onChanged: onDeductionChanged
            )
            AgreementMakeupCard(
                makeupEnabled: $makeupEnabled,
                makeupTitle: $makeupTitle,
                makeupPoints: $makeupPoints,
                makeupPointsCustomized: $makeupPointsCustomized,
                previewEarnBack: previewEarnBack
            )
            Button {
                onRecord()
            } label: {
                Text("記錄這個約定")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.doodle(.darkInk, fullWidth: true))
            .disabled(!canRecord)
            Text("\(child.name)會在「我的」頁看到這筆記錄和理由")
                .parentFont(.doodleBody(12))
                .parentInkSoft()
                .frame(maxWidth: .infinity, alignment: .center)
        }
    }
}

/// 「和○○的約定 🤝」＋目前星星數＋今日已扣（有每日上限時）。
private struct AgreementFormHeader: View {
    let child: UserProfile
    /// 父層的 `families.first`。
    let family: Family?
    /// 父層的 `todaysPenaltyTotal`（`PointsService.todaysPenaltyTotal(for:)`，有每日上限時才算）。
    let todaysPenaltyTotal: Int

    @Environment(\.doodleTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("和\(child.name)的約定")
                    .parentFont(.doodleDisplay(24))
                    .parentInk()
                    .scribbleUnderline(theme.gold)
                Text("🤝")
                    .font(.system(size: 22))
            }
            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    Text("目前 \(child.currentStars)")
                        .parentFont(.doodleHandwrite(15))
                        .parentInk()
                    Image(systemName: "star.fill")
                        .font(.footnote)
                        .foregroundStyle(theme.starIcon)
                }
                if let family, family.dailyPenaltyCapEnabled {
                    DoodlePill(
                        label: String(localized: "今日已扣 \(todaysPenaltyTotal) / \(family.dailyPenaltyCap)"),
                        fill: theme.paper,
                        font: .doodleHandwrite(13)
                    )
                }
                Spacer()
            }
        }
    }
}

/// 「為什麼呢？（必選）」：原因貼紙＋「＋ 自己寫」＋自己寫的輸入框（cream 卡）。
private struct AgreementReasonCard: View {
    let reasonTemplates: [String]
    @Binding var selectedReason: String?
    @Binding var customReason: String
    @Binding var useCustomReason: Bool
    @FocusState.Binding var customReasonFocused: Bool

    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.visualStyle) private var visualStyle

    /// 同父層 `isStyled`：B 糖果貼紙／C 清爽繪本。
    private var isStyled: Bool { parentStyle != .classic && !visualStyle.isLegacyLook }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("為什麼呢？（必選）")
                .parentFont(.doodleHandwrite(15))
                .parentInk()
            // 1.17 B／C：每顆貼紙（約 26pt 高）的排版框撐到 44pt、整塊可點（§5.2），列距
            // 改 0——上下兩列的 44pt 命中區剛好相接、不重疊（看起來的列間距約 18pt）。
            // 整塊上下各收回 8pt，貼紙和標題、卡片底緣的距離維持原樣；第一列與最後一列
            // 多出來的命中區伸進標題下方與卡片內距的空白，那裡沒有可點的東西。
            // 經典簡約兩條路照舊（列距 8、不收回）。
            WrapChipsLayout(spacing: 8, lineSpacing: isStyled ? 0 : nil) {
                ForEach(reasonTemplates, id: \.self) { reason in
                    AgreementReasonChip(
                        reason: reason,
                        selectedReason: $selectedReason,
                        useCustomReason: $useCustomReason,
                        customReasonFocused: $customReasonFocused
                    )
                }
                AgreementCustomReasonChip(
                    selectedReason: $selectedReason,
                    useCustomReason: $useCustomReason,
                    customReasonFocused: $customReasonFocused
                )
            }
            .padding(.vertical, isStyled ? -8 : 0)
            if useCustomReason {
                TextField("寫下這次的約定原因…", text: $customReason)
                    .focused($customReasonFocused)
                    .parentFont(.doodleHandwrite(16))
                    .parentInk()
                    .doodleFieldBox(fill: theme.paper)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle(background: theme.cream)
        .doodleShadowOffsetPadding()
    }
}

/// 一顆原因貼紙（沒收拾玩具／動手推人…）。
private struct AgreementReasonChip: View {
    let reason: String
    @Binding var selectedReason: String?
    @Binding var useCustomReason: Bool
    @FocusState.Binding var customReasonFocused: Bool

    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.visualStyle) private var visualStyle

    /// 同父層 `isStyled`：B 糖果貼紙／C 清爽繪本。
    private var isStyled: Bool { parentStyle != .classic && !visualStyle.isLegacyLook }

    var body: some View {
        let selected = !useCustomReason && selectedReason == reason
        return Button {
            selectedReason = reason
            useCustomReason = false
            customReasonFocused = false
        } label: {
            let chip = DoodleStickerChip(
                text: reason,
                fill: selected ? theme.primary : theme.paper,
                // 1.17：選中時交給 DoodleStickerChip 依風格決定字色——經典簡約
                // 與手繪 A 仍是白字（逐值不變），B／C 的 `theme.primary` 是淡色，
                // 白字只有 1.3–1.9:1，要回墨色。
                textColor: selected ? nil : theme.ink,
                tilt: selected ? -1.5 : 0,
                font: .doodleHandwrite(14)
            )
            if isStyled {
                chip.styleHitFrame()
            } else {
                chip
            }
        }
        .buttonStyle(.plain)
    }
}

/// "＋ 自己寫" ghost chip (dashed border in doodle mode).
private struct AgreementCustomReasonChip: View {
    @Binding var selectedReason: String?
    @Binding var useCustomReason: Bool
    @FocusState.Binding var customReasonFocused: Bool

    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    /// 同父層 `isStyled`：B 糖果貼紙／C 清爽繪本。
    private var isStyled: Bool { parentStyle != .classic && !visualStyle.isLegacyLook }

    var body: some View {
        Button {
            useCustomReason = true
            selectedReason = nil
            customReasonFocused = true
        } label: {
            if parentStyle == .classic {
                Text("＋ 自己寫")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(useCustomReason ? .white : .secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        Capsule().fill(useCustomReason ? theme.primary : ParentClassicColors.fieldFill)
                    )
            } else if isStyled {
                // 1.17 B／C：選中時和其他原因貼紙同一個樣子；未選是虛線膠囊（實色次要字，
                // 不旋轉、不半透明）。排版框和其他貼紙一樣撐到 44pt、整塊可點（§5.2）。
                Group {
                    if useCustomReason {
                        DoodleStickerChip(text: String(localized: "＋ 自己寫"), fill: theme.primary)
                    } else {
                        Text("＋ 自己寫")
                            .font(.styleCaption(visualStyle == .candy ? 14 : 13))
                            .foregroundStyle(tokens.inkSoft)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(tokens.surface))
                            .overlay(
                                Capsule().strokeBorder(
                                    tokens.inkSoft,
                                    style: StrokeStyle(lineWidth: 1.5, dash: [4, 3])
                                )
                            )
                    }
                }
                .styleHitFrame()
            } else {
                Text("＋ 自己寫")
                    .font(.doodleHandwrite(14))
                    .foregroundStyle(useCustomReason ? .white : theme.inkSoft)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(useCustomReason ? theme.primary : theme.paper.opacity(0.6))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(
                                useCustomReason ? theme.ink : theme.inkSoft,
                                style: StrokeStyle(lineWidth: 2, dash: useCustomReason ? [] : [4, 4])
                            )
                    )
                    .rotationEffect(.degrees(useCustomReason ? -1.5 : 0))
            }
        }
        .buttonStyle(.plain)
    }
}

/// 「扣幾顆星星」：− 數字 ＋ 步進鈕與上限說明（paper 卡）。
private struct AgreementDeductionCard: View {
    @Binding var starsToDeduct: Int
    /// 父層的 `capLocked`（今天已達每日扣星上限 → 步進鈕鎖在 0）。
    let capLocked: Bool
    /// 父層的 `maxDeductible`。
    let maxDeductible: Int
    /// 父層的 `deductionInk`（扣星數字的顏色）。
    let deductionInk: Color
    /// 改了扣星數之後：父層的 `syncMakeupPoints()`（補救星數跟著扣星數，直到家長自己調過）。
    let onChanged: () -> Void

    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.visualStyle) private var visualStyle

    /// 同父層 `isStyled`：B 糖果貼紙／C 清爽繪本。
    private var isStyled: Bool { parentStyle != .classic && !visualStyle.isLegacyLook }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("扣幾顆星星")
                .parentFont(.doodleHandwrite(15))
                .parentInk()
            HStack(spacing: 16) {
                AgreementStepButton(systemName: "minus") {
                    starsToDeduct = max(capLocked ? 0 : 1, starsToDeduct - 1)
                    onChanged()
                }
                .disabled(starsToDeduct <= (capLocked ? 0 : 1))
                HStack(spacing: 6) {
                    Text("−\(starsToDeduct)")
                        .font(parentStyle == .classic ? .title.bold() : (isStyled ? .styleNumber(30) : .doodleDisplay(28)))
                        .foregroundStyle(deductionInk)
                    if isStyled {
                        StyleStar(size: 22)
                    } else {
                        Image(systemName: "star.fill")
                            .font(.title3)
                            .foregroundStyle(theme.starIcon)
                    }
                }
                .frame(minWidth: 74)
                AgreementStepButton(systemName: "plus") {
                    starsToDeduct = min(maxDeductible, starsToDeduct + 1)
                    onChanged()
                }
                .disabled(starsToDeduct >= maxDeductible)
                Spacer()
            }
            if capLocked {
                Text("今天已達每日扣星上限，這筆約定不再扣星星（仍會記錄，也可以指派補救任務）")
                    .parentFont(.doodleBody(12))
                    .foregroundStyle(AgreementSheetView.deductionWarm)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("最多扣到 0 為止・每日上限可在設定調整")
                    .parentFont(.doodleBody(12))
                    .parentInkSoft()
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle(background: theme.paper)
        .doodleShadowOffsetPadding()
    }
}

/// 「🌱 給一個賺回來的機會」：補救任務名稱與賺回星數（lime 卡）。
private struct AgreementMakeupCard: View {
    @Binding var makeupEnabled: Bool
    @Binding var makeupTitle: String
    @Binding var makeupPoints: Int
    @Binding var makeupPointsCustomized: Bool
    /// 父層的 `previewEarnBack`（clamp 到預計實扣後的賺回星數；0＝不會建立補救任務）。
    let previewEarnBack: Int

    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.visualStyle) private var visualStyle

    /// 同父層 `isStyled`：B 糖果貼紙／C 清爽繪本。
    private var isStyled: Bool { parentStyle != .classic && !visualStyle.isLegacyLook }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(isOn: $makeupEnabled.animation(.easeInOut(duration: 0.15))) {
                Text("🌱 給一個賺回來的機會")
                    .parentFont(.doodleHandwrite(16))
                    .parentInk()
            }
            // 1.17：B／C 的 `primary` 是淡色填色，開關打開時幾乎看不出來；改用它的字色版
            // （經典簡約的 `primaryText` 就是 `primary`，逐值不變）。
            .tint(theme.primaryText)
            if makeupEnabled {
                TextField("補救任務名稱", text: $makeupTitle)
                    .parentFont(.doodleHandwrite(16))
                    .parentInk()
                    .doodleFieldBox(fill: theme.paper)
                HStack(spacing: 12) {
                    Text("賺回")
                        .parentFont(.doodleHandwrite(15))
                        .parentInk()
                    AgreementStepButton(systemName: "minus", size: 28) {
                        makeupPoints = max(1, makeupPoints - 1)
                        makeupPointsCustomized = true
                    }
                    .disabled(makeupPoints <= 1)
                    HStack(spacing: 4) {
                        Text("+\(makeupPoints)")
                            .font(parentStyle == .classic ? .title3.bold() : (isStyled ? .styleNumber(22) : .doodleDisplay(20)))
                            .parentInk()
                        if isStyled {
                            StyleStar(size: 15)
                        } else {
                            Image(systemName: "star.fill")
                                .font(.footnote)
                                .foregroundStyle(theme.starIcon)
                        }
                    }
                    .frame(minWidth: 52)
                    AgreementStepButton(systemName: "plus", size: 28) {
                        makeupPoints = min(20, makeupPoints + 1)
                        makeupPointsCustomized = true
                    }
                    .disabled(makeupPoints >= 20)
                    Spacer()
                }
                if previewEarnBack > 0 {
                    Text("完成「\(makeupTitle.isEmpty ? String(localized: "補救任務") : makeupTitle)」並通過審核後賺回 +\(previewEarnBack) ⭐")
                        .parentFont(.doodleBody(12))
                        .foregroundStyle(parentStyle == .classic ? Color.secondary : Color(hex: "3D5226"))
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    // 1.13：實扣 0（餘額 0 / 已達每日上限）→ 不會建立補救任務，
                    // 先講清楚，別讓小孩看到 ⭐⭐⭐ 卻只賺回 0。
                    Text("這次扣不到星星，不會建立補救任務")
                        .parentFont(.doodleBody(12))
                        .foregroundStyle(AgreementSheetView.deductionWarm)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text("這次不指派補救任務")
                    .parentFont(.doodleBody(12))
                    .parentInkSoft()
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle(background: theme.lime, tilt: 0.4, classicBackground: theme.lime.opacity(0.45))
        .doodleShadowOffsetPadding()
    }
}

// MARK: - History tab (記錄＋撤銷)

/// The recorded child's agreement history. Long-press (context menu) a
/// record to revoke it — confirmationDialog confirms, stars come back, the
/// record is tombstoned + deleted, and an unfinished makeup task retires.
struct AgreementHistoryView: View {
    let child: UserProfile

    @Environment(\.modelContext) private var modelContext
    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var parentStyle
    @Query private var families: [Family]
    @Query private var allProfiles: [UserProfile]

    @State private var pendingRevokeId: UUID?
    @State private var showRevokeConfirm = false

    private var records: [PenaltyRecord] {
        (child.penaltyRecords ?? []).sorted { $0.createdAt > $1.createdAt }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if records.isEmpty {
                VStack(spacing: 10) {
                    Text("還沒有任何約定記錄")
                        .parentFont(.doodleHandwrite(16))
                        .parentInk()
                    Text("在「記約定」分頁記下第一筆吧")
                        .parentFont(.doodleBody(13))
                        .parentInkSoft()
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
                .doodleCardStyle(background: theme.cream)
                .doodleShadowOffsetPadding()
            } else {
                Text("長按記錄可撤銷（星星會退回）")
                    .parentFont(.doodleBody(12))
                    .parentInkSoft()
                ForEach(records, id: \.id) { record in
                    AgreementRecordCard(record: record, style: .parent)
                        .doodleShadowOffsetPadding()
                        .contextMenu {
                            Button(role: .destructive) {
                                pendingRevokeId = record.id
                                showRevokeConfirm = true
                            } label: {
                                Label("撤銷這筆約定", systemImage: "arrow.uturn.backward")
                            }
                        }
                }
            }
        }
        .confirmationDialog(
            "撤銷這筆約定？",
            isPresented: $showRevokeConfirm,
            titleVisibility: .visible
        ) {
            Button("撤銷並退回星星", role: .destructive) {
                revoke(id: pendingRevokeId)
            }
            Button("取消", role: .cancel) {
                pendingRevokeId = nil
            }
        } message: {
            Text("扣掉的星星會退回給\(child.name)，記錄將被刪除（其他裝置同步時也會一併移除）。")
        }
    }

    private func revoke(id: UUID?) {
        guard let id,
              let record = (child.penaltyRecords ?? []).first(where: { $0.id == id }),
              let family = families.primary else { return }
        // Refund the net deduction, then tombstone + delete so other devices
        // apply the revoke instead of resurrecting the record.
        _ = PointsService.revokePenalty(record: record, child: child)
        guard !StarEventRecorder.shared.transactionFailed else {
            // 1.17：退星的事件寫不進去就整個放棄——記錄留著，家長可以再撤銷一次。
            StarEventRecorder.shared.discard()
            modelContext.rollback()
            pendingRevokeId = nil
            return
        }
        family.appendTombstone(id: record.id, kind: .penalty)
        // An unfinished makeup task loses its purpose: mark it expired
        // (never hard-delete a TaskInstance — history is sacred, and the
        // statusRank merge propagates the retirement to other devices).
        if let mid = record.makeupInstanceId,
           let instance = (child.makeupInstances ?? []).first(where: { $0.id == mid }),
           instance.status == .pending || instance.status == .submitted || instance.status == .rejected {
            instance.status = .expired
            instance.updatedAt = Date()
        }
        modelContext.delete(record)
        pendingRevokeId = nil
        do {
            try modelContext.save()
            StarEventRecorder.shared.commit()
        } catch {
            StarEventRecorder.shared.discard()
            // 同上：1.16 本來就 return，rollback 是 1.17 才有的。
            if StarEventRecorder.shared.isRecording { modelContext.rollback() }
            print("[Agreement] revoke save failed: \(error)")
            return
        }
        CloudKitSyncService.shared.sync(family: family, profiles: allProfiles, context: modelContext)
    }
}

// MARK: - Shared record card (parent history + child "我的" page)

/// One agreement record card — the `.rec` element from agreement-page.html.
/// `style: .parent` renders style-aware (doodle/classic); `.child` always
/// renders the doodle face (child screens never see classic).
struct AgreementRecordCard: View {
    enum Style { case parent, child }

    let record: PenaltyRecord
    var style: Style = .child

    @Environment(\.doodleTheme) private var theme
    /// 1.17（DESIGN_1.17_STYLES.md §5.2）：B／C 不得有墨色硬陰影、旋轉、半透明——
    /// 2pt 墨框膠囊、`opacity(0.72)` 與懸在卡框外的旋轉章全部只留給 classic。
    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    private var redeemed: Bool { record.statusEnum == .redeemed }

    /// 家長選經典簡約（`.classic`）或畫面在 1.16 手繪分支時走 legacy。
    private var isStyled: Bool { parentStyle != .classic && !visualStyle.isLegacyLook }

    private var candy: Bool { visualStyle == .candy }

    /// 1.13：卡上的「賺回 +N」與今天頁補救卡、審核列同一個數字——取補救
    /// 任務實際承諾的星數（已 clamp 到實扣），找不到實例時退回剩餘扣數。
    private var earnBackStars: Int {
        guard let makeupId = record.makeupInstanceId,
              let instance = (record.child?.makeupInstances ?? []).first(where: { $0.id == makeupId })
        else { return record.remainingStars }
        return min(record.remainingStars, instance.makeupPointValue)
    }

    var body: some View {
        if isStyled {
            styledBody
        } else {
            legacyBody
        }
    }

    // MARK: 1.17 糖果貼紙／清爽繪本

    /// 卡內全部平面：白／淡色底、無墨框、無旋轉、無半透明。已賺回的卡改用
    /// 綠底＋實心「已賺回」狀態膠囊（`AgreementRedeemedStamp` 的 B／C 分支）。
    private var styledBody: some View {
        VStack(alignment: .leading, spacing: candy ? 7 : 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(record.reason)
                    .font(.styleTitle(candy ? 16 : 15))
                    .foregroundStyle(styledInk)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 6)
                HStack(spacing: 3) {
                    Text("−\(record.stars)")
                        .font(.styleNumber(candy ? 17 : 16))
                        .foregroundStyle(styledDeductionInk)
                    StyleStar(size: 13)
                }
                .fixedSize()
                .accessibilityElement()
                .accessibilityLabel(Text("扣 \(record.stars) 顆星"))
            }

            Text(timeLine)
                .font(.styleCaption(candy ? 13 : 12.5))
                .foregroundStyle(styledSubInk)

            if redeemed {
                AgreementRedeemedStamp()
            } else if record.makeupInstanceId != nil {
                styledMakeupRow
            }
        }
        .padding(candy ? 14 : 13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle(
            background: styledFill,
            cornerRadius: tokens.cardRadius,
            border: styledBorder,
            flat: styledFlat
        )
    }

    /// 「做『X』賺回 +N ⭐」——1.16 是 2pt 墨框膠囊，B／C 改成無框的淡綠膠囊。
    private var styledMakeupRow: some View {
        HStack(spacing: 6) {
            Text("做「\(record.makeupTitle)」賺回")
                .font(.styleCaption(candy ? 13 : 12.5))
            Spacer(minLength: 6)
            HStack(spacing: 3) {
                Text("+\(earnBackStars)")
                    .font(.styleNumber(candy ? 14 : 13))
                StyleStar(size: 12)
            }
            .fixedSize()
        }
        .foregroundStyle(candy ? tokens.ink : AgreementRedeemedStamp.storybookInk)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(
            Capsule().fill(
                candy ? Self.candyMakeupTint : AgreementRedeemedStamp.storybookTintBg
            )
        )
    }

    /// B 的淡綠（＝糖果貼紙的 hygiene 類別淡底）；C 用 `E2F7F1`／`0E7C66`。
    private static let candyMakeupTint = Color(hex: "D6F5CF")

    /// 已賺回＝綠卡；小孩端的卡疊在白色「和爸媽的約定」卡裡，所以未完成的卡
    /// 改用淡底（B `#EAF6FF`／C 暖灰）才分得出層次；家長端是白卡直接放在頁面上。
    private var styledFill: Color {
        if redeemed {
            return candy ? tokens.doneFill : AgreementRedeemedStamp.storybookTintBg
        }
        if style == .child {
            return candy ? tokens.bg : tokens.warmGray
        }
        return tokens.surface
    }

    private var styledBorder: Color? {
        if redeemed {
            return candy ? nil : AgreementRedeemedStamp.storybookTintBorder
        }
        if style == .child, !candy { return tokens.divider }
        return nil
    }

    /// 卡中卡不再加柔影（避免白卡上浮兩層）。
    private var styledFlat: Bool { style == .child }

    private var styledInk: Color {
        if candy { return tokens.ink }
        return redeemed ? AgreementRedeemedStamp.storybookInk : tokens.ink
    }

    private var styledSubInk: Color {
        if candy { return tokens.ink }
        return redeemed ? AgreementRedeemedStamp.storybookInk : tokens.inkSoft
    }

    /// 扣星數：B 的糖果／淡色底一律墨色；C 用約定色組的暖紅。
    private var styledDeductionInk: Color {
        candy ? tokens.ink : Color(hex: "A0421A")
    }

    // MARK: 1.16 原樣（經典簡約）

    private var legacyBody: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                text(record.reason, handwrite: 16)
                Spacer()
                HStack(spacing: 3) {
                    Text("−\(record.stars)")
                        .font(.doodleDisplay(18))
                        .foregroundStyle(AgreementSheetView.deductionWarm)
                    Image(systemName: "star.fill")
                        .font(.footnote)
                        .foregroundStyle(theme.starIcon)
                }
            }
            text(timeLine, body: 12, soft: true)
            if !redeemed, record.makeupInstanceId != nil {
                HStack {
                    text(String(localized: "做「\(record.makeupTitle)」賺回"), body: 12, makeupInk: true)
                    Spacer()
                    text("+\(earnBackStars) ⭐", handwrite: 14, makeupInk: true)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Capsule().fill(theme.lime))
                .overlay(Capsule().stroke(theme.ink, lineWidth: 2))
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle(background: theme.cream, cornerRadius: 16)
        .opacity(redeemed ? 0.72 : 1)
        .overlay(alignment: .topTrailing) {
            if redeemed {
                // 章樣式抽為共用元件（AgreementNoticeView.swift）—
                // 今天頁的今日約定卡蓋同一顆章。
                AgreementRedeemedStamp()
                    .offset(x: 4, y: -10)
            }
        }
    }

    private var timeLine: String {
        let base = "\(record.createdAt.relativeString) \(record.createdAt.timeString)"
        if redeemed {
            return String(localized: "\(base)・補救完成，星星已加回")
        }
        return base
    }

    /// Text helper: parent style renders style-aware fonts, child style
    /// keeps the doodle face unconditionally.
    @ViewBuilder
    private func text(
        _ string: String,
        handwrite: CGFloat? = nil,
        body bodySize: CGFloat? = nil,
        soft: Bool = false,
        makeupInk: Bool = false
    ) -> some View {
        let font: Font = handwrite != nil ? .doodleHandwrite(handwrite!) : .doodleBody(bodySize ?? 14)
        let color: Color = makeupInk ? Color(hex: "3D5226") : (soft ? theme.inkSoft : theme.ink)
        if style == .parent {
            Text(string)
                .parentFont(handwrite != nil ? .doodleHandwrite(handwrite!) : .doodleBody(bodySize ?? 14))
                .foregroundStyle(color)
        } else {
            Text(string)
                .font(font)
                .foregroundStyle(color)
        }
    }
}

// MARK: - Step button (stepper − / ＋)

/// Square doodle step button (34pt, ink border, hard mini-shadow) — the
/// `.stepbtn` element from the design card. Classic: tinted circle button.
struct AgreementStepButton: View {
    let systemName: String
    var size: CGFloat = 34
    var action: () -> Void

    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.visualStyle) private var visualStyle

    var body: some View {
        if parentStyle != .classic && !visualStyle.isLegacyLook {
            // 1.17 B／C：頂列圓鈕的白圓（B 藍柔影、C 細邊）；停用換實色淡底＋次要色、
            // 不再整顆 35% 半透明（§5.2）。視覺維持 34／28pt，命中區撐到 44 以上。
            Button(action: action) {
                StyleCircleFace(systemName: systemName, diameter: size + 2, iconSize: size * 0.42)
                    .styleHitArea(max(5, (46 - size) / 2))
            }
            .buttonStyle(StylePressScaleButtonStyle())
        } else {
            legacyBody
        }
    }

    /// 1.8 經典簡約與 1.16 手繪 A，原樣。
    private var legacyBody: some View {
        Button(action: action) {
            if parentStyle == .classic {
                Image(systemName: systemName)
                    .font(.system(size: size * 0.42, weight: .bold))
                    .foregroundStyle(theme.primaryText)
                    .frame(width: size, height: size)
                    .background(Circle().fill(theme.primary.opacity(0.15)))
            } else {
                Image(systemName: systemName)
                    .font(.system(size: size * 0.42, weight: .heavy))
                    .foregroundStyle(theme.ink)
                    .frame(width: size, height: size)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(theme.paper)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(theme.ink, lineWidth: 2.5)
                    )
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(theme.ink)
                            .offset(x: 2, y: 2)
                    )
            }
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.35)
    }
}

// MARK: - Wrapping chips layout

/// Minimal flow layout for the reason chips — wraps to the next row when a
/// chip would overflow the proposed width.
struct WrapChipsLayout: Layout {
    var spacing: CGFloat = 8
    /// 列與列的距離；nil＝同 `spacing`（1.16 的行為）。1.17 B／C 的貼紙排版框已撐到
    /// 44pt，列距傳 0。
    var lineSpacing: CGFloat? = nil

    private var rowSpacing: CGFloat { lineSpacing ?? spacing }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var maxX: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                x = 0
                y += rowHeight + rowSpacing
                rowHeight = 0
            }
            x += size.width + spacing
            maxX = max(maxX, x - spacing)
            rowHeight = max(rowHeight, size.height)
        }
        let width = maxWidth == .infinity ? maxX : maxWidth
        return CGSize(width: width, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + rowSpacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: .unspecified)
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
