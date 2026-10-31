import SwiftUI

/// Grid of the four palettes (Pink / Blue / Green / Purple).
/// Tapping a tile writes ThemeManager, which persists **per-child** —
/// 阿倢 can stay on 粉紅 while 沛沛 picks 粉藍.
struct DoodlePaletteSwitcher: View {
    @Bindable private var manager = ThemeManager.shared
    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var parentStyle
    /// 1.17（DESIGN_1.17_STYLES.md §3「DoodlePaletteSwitcher」）：
    /// B＝白底圓角 24 容器＋4 個 56pt 糖果色圓（4pt 白邊），選中＝墨色 3pt 外環＋白底勾勾；
    /// C＝暖灰容器＋4 個 50pt 按鈕色圓，選中＝雙環（底色 3pt＋墨色 2.5pt）＋白勾。
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    private var isStyled: Bool { parentStyle != .classic && !visualStyle.isLegacyLook }

    var body: some View {
        if isStyled {
            styledBody
        } else {
            legacyBody
        }
    }

    // MARK: 1.17 B／C

    private var styledBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            StyleSectionHeader(title: "主題顏色")

            HStack(spacing: 4) {
                ForEach(DoodlePalette.allCases) { palette in
                    styledTile(palette)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(
                    cornerRadius: visualStyle == .candy ? 24 : 22,
                    style: .continuous
                )
                .fill(visualStyle == .candy ? tokens.surface : tokens.warmGray)
                .shadow(
                    color: visualStyle == .candy ? tokens.cardShadowColor : .clear,
                    radius: 9, x: 0, y: 8
                )
            )
        }
    }

    @ViewBuilder
    private func styledTile(_ palette: DoodlePalette) -> some View {
        let candy = visualStyle == .candy
        let swatch = StyleTokens.resolve(style: visualStyle, palette: palette)
        let dot = candy ? swatch.candy : swatch.button
        let selected = manager.palette == palette
        let size: CGFloat = candy ? 56 : 50

        Button {
            guard manager.palette != palette else { return }
            manager.choose(palette)
            let haptic = UIImpactFeedbackGenerator(style: .light)
            haptic.impactOccurred()
        } label: {
            VStack(spacing: candy ? 4 : 6) {
                ZStack {
                    Circle()
                        .fill(dot)
                        .frame(width: size, height: size)
                        .shadow(color: swatch.shadowTint.opacity(selected ? 0.40 : 0.28),
                                radius: 6, x: 0, y: 5)
                        .overlay(
                            Circle().strokeBorder(Color.white, lineWidth: candy ? 4 : 0)
                        )
                        // 選中外環：B 單環墨色；C 雙環（容器色＋墨色）
                        .overlay {
                            if selected {
                                if candy {
                                    Circle().strokeBorder(tokens.ink, lineWidth: 3).padding(-3)
                                } else {
                                    Circle().strokeBorder(tokens.warmGray, lineWidth: 3).padding(-3)
                                        .overlay(
                                            Circle().strokeBorder(tokens.ink, lineWidth: 2.5)
                                                .padding(-5.5)
                                        )
                                }
                            }
                        }

                    if selected {
                        if candy {
                            Image(systemName: "checkmark")
                                .font(.system(size: 14, weight: .black))
                                .foregroundStyle(tokens.ink)
                                .frame(width: 26, height: 26)
                                .background(Circle().fill(Color.white))
                        } else {
                            Image(systemName: "checkmark")
                                .font(.system(size: 16, weight: .black))
                                .foregroundStyle(Color.white)
                        }
                    }
                }
                .frame(height: size + 8)

                Text(palette.displayName)
                    .font(.styleCaption(candy ? 14 : 13))
                    .fontWeight(selected ? .heavy : .bold)
                    .foregroundStyle(selected ? tokens.ink : tokens.inkSoft)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(palette.displayName)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    // MARK: 1.16 原樣（經典簡約的家長）

    private var legacyBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("主題顏色")
                .parentFont(.doodleHeadline())
                .parentInk()
                .scribbleUnderline()

            // 1.17.1：四格各佔等寬一欄（同 B／C 的主題色列與上方畫面風格卡的排法）。1.16 是 74pt 固定寬
            // ＋間距 12＝332pt 靠左排：手機手繪塗鴉的卡內只有約 291pt，整張卡被撐寬、左右凸出上方的卡；
            // iPad 的全寬卡則四格擠在左邊、右半空白。
            HStack(spacing: Self.legacyTileSpacing) {
                ForEach(DoodlePalette.allCases) { palette in
                    tile(palette)
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle()
    }

    @ViewBuilder
    private func tile(_ palette: DoodlePalette) -> some View {
        let t = DoodleTheme.forPalette(palette)
        let selected = manager.palette == palette

        Button {
            manager.choose(palette)
            let haptic = UIImpactFeedbackGenerator(style: .light)
            haptic.impactOccurred()
        } label: {
            VStack(spacing: 6) {
                ZStack {
                    // Background preview (bg gradient of this palette)
                    LinearGradient(
                        colors: [t.bgA, t.bgB, t.bgC],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    HStack(spacing: 3) {
                        Circle().fill(t.primary).frame(width: 12, height: 12)
                        Circle().fill(t.secondary).frame(width: 12, height: 12)
                    }
                }
                .frame(width: 62, height: 46)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(
                            parentStyle == .classic ? (selected ? t.primary : Color(.separator)) : t.ink,
                            lineWidth: selected ? 3.5 : 2
                        )
                )
                .overlay(alignment: .topTrailing) {
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(
                                parentStyle == .classic ? Color.white : t.ink,
                                parentStyle == .classic ? t.primary : theme.yellow
                            )
                            .offset(x: 6, y: -6)
                    }
                }
                .rotationEffect(.degrees(selected && parentStyle == .doodle ? -3 : 0))

                Self.legacyName(emoji: palette.emoji, name: palette.displayName)
            }
            // 左右不留 6pt：四格最窄 4×62＋3×4＝260pt，放得進手機的卡；欄寬由 maxWidth 平分。
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// 1.16 主題色格（62pt 寬）之間的最小間距；實際間距由等寬欄位撐開。
    static let legacyTileSpacing: CGFloat = 4

    /// 主題色卡的名稱（1.16：emoji＋名稱、手寫字 13）。
    ///
    /// 日文名稱是假名，字與字之間都能斷行：375pt 寬的「我的」頁四格比名稱窄、設定頁的 List 列連
    /// 6.9 吋都比名稱窄，「グリーン」「パープル」會斷成「グリー／ン」「パープ／ル」。假名名稱改成
    /// 一行、放不下就整體縮小（最多 0.8），高度固定（List 列高少算時不被擠小，同畫面風格卡的名稱）。
    /// 中文（兩個字）與英文（單字不會從中間斷）照 1.16 不加限制：加了 lineLimit，設定頁 List 估列高
    /// 的那一輪也跟著變，375pt 中文／英文設定頁主題色列上方的空白就變了（實測），所以只動假名名稱。
    static func legacyName(emoji: String, name: String) -> some View {
        let singleLine = nameBreaksMidWord(name)
        return Text("\(emoji) \(name)")
            .parentFont(.doodleBody(13))
            .parentInk()
            .lineLimit(singleLine ? 1 : nil)
            .minimumScaleFactor(singleLine ? 0.8 : 1)
            .fixedSize(horizontal: false, vertical: singleLine)
    }

    /// 名稱含平假名／片假名（U+3040–30FF，含長音「ー」）：字與字之間都能斷行，要一行。
    nonisolated static func nameBreaksMidWord(_ name: String) -> Bool {
        name.unicodeScalars.contains { (0x3040...0x30FF).contains($0.value) }
    }
}

// MARK: - 1.17 畫面風格切換卡（DESIGN_1.17_STYLES.md §3「ParentStyleSwitcher」、§4.4）

/// 「畫面風格」預覽卡。小孩的「我的」頁給三張一列（手繪塗鴉／糖果貼紙／清爽繪本），
/// 家長設定 → 外觀給四張 2×2（多一張經典簡約）。
///
/// 選中樣式：B＝白底＋4pt 墨框＋墨色「使用中」膠囊；C＝主題 `tint` 底＋2.5pt
/// `button` 框＋`tint` 膠囊裡放 `button` 色小圓勾＋`text` 色「使用中」。
/// 手繪塗鴉（以及經典簡約的家長端）走 1.16 ParentStyleSwitcher 的卡（970e021 :100-173）：
/// 縮圖裁 12pt 圓角、墨框 2／3.5pt、右上勾勾（墨色＋黃）、emoji＋名稱＋一行說明；
/// 經典簡約只把描邊與勾勾換成原生顏色（primary／separator、白＋primary），卡上只放名稱。
/// 切換即時生效（寫 `visualStyle.<ownerID>`）並給一次輕觸覺回饋。
struct VisualStyleSwitcher: View {
    /// 這個人可以選的風格。預設是小孩的三張；家長端傳 `VisualStyle.parentChoices`。
    var choices: [VisualStyle] = VisualStyle.childChoices
    var title: LocalizedStringKey = "畫面風格"
    /// 標題右側的說明（小孩：「只會改變你的畫面」）。三張卡時右側放不下，
    /// 家長端改用 `footnote` 把同一句話放在卡片下方。塗鴉路（1.16 的卡）沒有標題右側，
    /// 沒給 `footnote` 時把它放到卡片下方。
    var caption: LocalizedStringKey? = "只會改變你的畫面"
    /// 卡片下方的說明（家長：「只改變你自己的畫面…」）。
    var footnote: LocalizedStringKey? = nil

    @Bindable private var manager = ThemeManager.shared
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens
    @Environment(\.doodleTheme) private var theme
    /// 家長選了經典簡約：整個家長端走原生畫法，這張切換卡也要跟著（不然
    /// 經典簡約的設定頁會中間卡一塊糖果色）。
    @Environment(\.parentUIStyle) private var parentStyle

    private var candy: Bool { visualStyle == .candy }
    /// 三張卡並排時每張只剩約 104pt，字級要跟著降一階；2×2 的卡和兩張並排一樣寬，不用降。
    private var compact: Bool { Self.isCompact(choices: choices) }

    var body: some View {
        switch Self.bodyVariant(visualStyle: visualStyle, parentStyle: parentStyle) {
        case .legacy: legacyBody
        case .styled: styledBody
        }
    }

    enum BodyVariant {
        case legacy, styled
    }

    /// 糖果貼紙／清爽繪本卡上縮圖的最大寬度（高度照 137:100 跟著封頂，約 131pt）。
    /// 手機最寬的家長 2×2（6.9 吋）縮圖約 161pt，碰不到這個值；iPad 的卡再寬，縮圖都停在這裡。
    static let styledPreviewMaxWidth: CGFloat = 180

    /// 手繪塗鴉（`isLegacyLook`）走 1.16 的卡；家長選了經典簡約也走它（整個家長端是原生畫法，
    /// 這張卡不能中間卡一塊糖果色），只是描邊與勾勾換成原生顏色。糖果貼紙／清爽繪本走 1.17 的卡。
    static func bodyVariant(visualStyle: VisualStyle, parentStyle: ParentUIStyle) -> BodyVariant {
        (parentStyle == .classic || visualStyle.isLegacyLook) ? .legacy : .styled
    }

    /// 卡片排法：三張以內一列；四張（家長）2×2——B／C 的 137×100 縮圖四張一列每張只剩約 74pt，
    /// 塗鴉卡的 emoji＋名稱在 375pt 寬的機器也塞不進一行。
    static func rows(for choices: [VisualStyle]) -> [[VisualStyle]] {
        guard choices.count > 3 else { return [choices] }
        return stride(from: 0, to: choices.count, by: 2).map { start in
            Array(choices[start..<min(start + 2, choices.count)])
        }
    }

    /// 只有一列三張才縮字級。
    static func isCompact(choices: [VisualStyle]) -> Bool {
        (rows(for: choices).first?.count ?? 0) > 2
    }

    /// 卡片容器（三條樣式共用）：`rows(for:)` 排成一列或 2×2；奇數張時最後一列補空位，
    /// 讓每張卡和上一列一樣寬。
    @ViewBuilder
    private func cardGrid<Tile: View>(
        spacing: CGFloat,
        alignment: VerticalAlignment,
        @ViewBuilder tile: @escaping (VisualStyle) -> Tile
    ) -> some View {
        let rows = Self.rows(for: choices)
        let perRow = rows.first?.count ?? 0
        VStack(spacing: spacing) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(alignment: alignment, spacing: spacing) {
                    ForEach(row) { style in
                        tile(style)
                    }
                    ForEach(0..<max(0, perRow - row.count), id: \.self) { _ in
                        Color.clear.frame(maxWidth: .infinity)
                    }
                }
            }
        }
    }

    // MARK: 1.17 B／C

    private var styledBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .bottom, spacing: 10) {
                Text(title)
                    .font(.styleHeadline(candy ? 21 : 20))
                    .foregroundStyle(tokens.ink)
                    .scribbleUnderline()
                Spacer(minLength: 8)
                if let caption {
                    Text(caption)
                        .font(.styleCaption(candy ? 13 : 13))
                        .foregroundStyle(tokens.inkSoft)
                }
            }
            .padding(.top, 4)

            cardGrid(spacing: compact ? 8 : 12, alignment: .center) { style in
                tile(style)
            }

            if let footnote {
                Text(footnote)
                    .font(.styleCaption(candy ? 13 : 12.5))
                    .foregroundStyle(tokens.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func tile(_ style: VisualStyle) -> some View {
        let selected = manager.style == style

        Button {
            guard manager.style != style else { return }
            manager.chooseStyle(style)
            let haptic = UIImpactFeedbackGenerator(style: .light)
            haptic.impactOccurred()
        } label: {
            VStack(spacing: 6) {
                VisualStylePreview(style: style, palette: manager.palette)
                    // 1.17.1 iPad：縮圖照卡寬等比放大，iPad 的卡寬是手機的兩三倍，縮圖跟著長到約
                    // 200–390pt 高（塗鴉縮圖被 scaleEffect 放大 2.4–3.9 倍）。和縮圖固定 50pt 的手繪塗鴉／
                    // 經典簡約來回切時整塊忽大忽小。封頂在手機的最大寬度之上，手機一點不變。
                    .frame(maxWidth: Self.styledPreviewMaxWidth)
                Text(style.displayName)
                    .font(.styleTitle(compact ? 14 : (candy ? 17 : 16)))
                    .foregroundStyle(tokens.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if selected {
                    inUseBadge
                } else {
                    Text("點一下試試")
                        .font(.styleCaption(compact ? 11.5 : (candy ? 13 : 12.5)))
                        .foregroundStyle(tokens.inkSoft)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .padding(.vertical, 1)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, compact ? 6 : 8)
            .padding(.top, 8)
            .padding(.bottom, 10)
            .background(tileBackground(selected: selected))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(style.displayName)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    // MARK: 手繪塗鴉／經典簡約（1.16 ParentStyleSwitcher 的卡，改成三選一／四選一）

    private var legacyBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .parentFont(.doodleHeadline())
                .parentInk()
                .scribbleUnderline()

            cardGrid(spacing: 12, alignment: .top) { style in
                legacyTile(style)
            }

            // 1.16 的卡只有卡片下方一行說明（970e021 :112-114）。小孩那句「只會改變你的畫面」
            // 在 1.17 的卡是標題右側的 caption；這條路沒有標題右側，照 1.16 放到卡片下方，
            // 選塗鴉的小孩才看得到。家長端傳的是 footnote（caption 為 nil），和第 4 批一樣。
            if let note = footnote ?? caption {
                Text(note)
                    .parentFont(.doodleBody(12))
                    .parentInkSoft()
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle()
    }

    /// 經典簡約的家長端：描邊與勾勾用原生顏色、卡上只放名稱（1.16 ParentStyleSwitcher
    /// 判斷描邊顏色用的就是 `parentStyle == .classic`）。
    private var nativeChrome: Bool { parentStyle == .classic }

    @ViewBuilder
    private func legacyTile(_ style: VisualStyle) -> some View {
        let selected = manager.style == style
        let check = Self.legacyCheckColors(native: nativeChrome, theme: theme)

        Button {
            guard manager.style != style else { return }
            manager.chooseStyle(style)
            let haptic = UIImpactFeedbackGenerator(style: .light)
            haptic.impactOccurred()
        } label: {
            VStack(spacing: 6) {
                VisualStylePreview(style: style, palette: manager.palette, fixedHeight: 50)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(
                                Self.legacyStrokeColor(selected: selected, native: nativeChrome, theme: theme),
                                lineWidth: selected ? 3.5 : 2
                            )
                    )
                    .overlay(alignment: .topTrailing) {
                        if selected {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 18, weight: .bold))
                                .foregroundStyle(check.symbol, check.circle)
                                .offset(x: 6, y: -6)
                        }
                    }

                if nativeChrome {
                    Text(style.displayName)
                        .parentFont(.doodleBody(13))
                        .parentInk()
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                } else {
                    // 1.16 的 emoji＋名稱＋說明（970e021 :154-159）。三張一列在 375pt 寬的機器
                    // 每張只剩約 82pt：名稱一行最多縮到 0.6、說明最多兩行（英日文會用到）。
                    // 名稱只准為了寬度縮字、高度固定：設定頁的 List 列算高時，說明折成兩行的
                    // 那張卡會少給一行高，名稱若可以縮高就會被擠成 0.6（英日文實測），
                    // 固定後 List 會照兩行說明把列撐高。
                    Text(verbatim: "\(style.emoji) \(style.displayName)")
                        .parentFont(.doodleBody(13))
                        .parentInk()
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(style.caption)
                        .parentFont(.doodleBody(11))
                        .parentInkSoft()
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            nativeChrome ? Text(style.displayName) : Text("\(style.displayName)：\(style.caption)")
        )
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    /// 1.16 ParentStyleSwitcher.strokeColor（970e021 :168-173）：
    /// 原生＝選中 `primary`／未選 `separator`；塗鴉＝墨色（線寬另外用 2／3.5 分選中）。
    static func legacyStrokeColor(selected: Bool, native: Bool, theme: DoodleTheme) -> Color {
        if native { return selected ? theme.primary : Color(.separator) }
        return theme.ink
    }

    /// 1.16 的右上勾勾（970e021 :144-150）：原生＝白色符號＋`primary` 圓底；塗鴉＝墨色符號＋黃色圓底。
    static func legacyCheckColors(native: Bool, theme: DoodleTheme) -> (symbol: Color, circle: Color) {
        native ? (Color.white, theme.primary) : (theme.ink, theme.yellow)
    }

    @ViewBuilder
    private func tileBackground(selected: Bool) -> some View {
        let radius: CGFloat = candy ? 24 : 22
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)

        if candy {
            shape
                .fill(tokens.surface)
                .shadow(
                    color: selected
                        ? Color(red: 31 / 255, green: 42 / 255, blue: 68 / 255).opacity(0.20)
                        : tokens.cardShadowColor,
                    radius: selected ? 10 : 9,
                    x: 0,
                    y: selected ? 10 : 8
                )
                .overlay(
                    shape.strokeBorder(selected ? tokens.ink : Color.white, lineWidth: 4)
                )
        } else {
            shape
                .fill(selected ? tokens.tint : tokens.surface)
                .shadow(
                    color: selected ? tokens.shadowTint.opacity(0.16) : tokens.cardShadowColor,
                    radius: 8, x: 0, y: 6
                )
                .overlay(
                    shape.strokeBorder(
                        selected ? tokens.button : tokens.cardBorder,
                        lineWidth: selected ? 2.5 : 1.5
                    )
                )
        }
    }

    @ViewBuilder
    private var inUseBadge: some View {
        if candy {
            HStack(spacing: 3) {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .black))
                    .foregroundStyle(tokens.inkButtonIcon)
                Text("使用中")
                    .font(.styleTitle(13))
                    .foregroundStyle(tokens.inkButtonText)
            }
            .padding(.leading, 6)
            .padding(.trailing, 10)
            .padding(.vertical, 2)
            .background(Capsule().fill(tokens.inkButtonFill))
        } else {
            HStack(spacing: 4) {
                Image(systemName: "checkmark")
                    .font(.system(size: 9, weight: .black))
                    .foregroundStyle(Color.white)
                    .frame(width: 16, height: 16)
                    .background(Circle().fill(tokens.button))
                Text("使用中")
                    .font(.styleTitle(12.5))
                    .foregroundStyle(tokens.text)
            }
            .padding(.leading, 4)
            .padding(.trailing, 10)
            .padding(.vertical, 1)
            .background(Capsule().fill(tokens.tint))
        }
    }
}

/// 風格卡上的縮圖：B／C 用同一組「進度卡＋待完成列＋已完成列」把兩種風格的
/// 底色、描邊與完成徽章畫法講清楚（對應設計稿 B-me／C-me 的 137×100 SVG）；
/// 手繪塗鴉是 1.16 的格線紙＋奶油色墨框卡；經典簡約是原生群組清單。
/// 這裡不讀環境值——縮圖要畫的是「那個風格長什麼樣」，不是目前的風格；塗鴉縮圖跟主題色，
/// 但也是由呼叫端把 `palette` 傳進來、讀 `DoodleTheme.legacy(palette)`。
struct VisualStylePreview: View {
    let style: VisualStyle
    /// 塗鴉縮圖的主題色（格線紙、淡藍線、奶油卡、墨框都照 1.16 色票）；
    /// B／C／經典的縮圖是固定色，不用它。
    var palette: DoodlePalette = .pink
    /// 縮圖的固定高度。內容的三列高度是寫死的（自然高 `naturalHeight`），
    /// 直接套 `.frame(height:)` 會把上下兩列切掉——所以改成等比縮放後再量尺寸。
    /// nil＝照容器寬度等比放（B／C 的切換卡）。
    var fixedHeight: CGFloat? = nil

    /// 內容的自然尺寸：設計稿的 137×100 SVG，三列 22＋21＋21、間距 5×2、內距 7×2。
    private static let naturalWidth: CGFloat = 137
    private static let naturalHeight: CGFloat = 88
    /// 1.16 的塗鴉縮圖畫在 84×50 的框裡（970e021 :133）；放進自然框時尺寸一律乘這個值，
    /// 塗鴉路的卡再用 `fixedHeight: 50` 縮回去，就是 1.16 那張 50pt 高的縮圖。
    /// （fileprivate：縮圖內容 `VisualStylePreviewCanvas` 的塗鴉縮圖要用。）
    fileprivate static let legacyScale: CGFloat = naturalHeight / 50

    /// 自然框（137×88）整個放進 `size` 的等比縮放倍數（B／C 卡上的塗鴉縮圖用）。
    static func fitScale(for size: CGSize) -> CGFloat {
        min(size.width / naturalWidth, size.height / naturalHeight)
    }

    var body: some View {
        if let fixedHeight {
            let scale = fixedHeight / Self.naturalHeight
            VisualStylePreviewCanvas(style: style, palette: palette)
                .frame(width: Self.naturalWidth, height: Self.naturalHeight)
                .scaleEffect(scale)
                .frame(width: Self.naturalWidth * scale, height: fixedHeight)
                .accessibilityHidden(true)
        } else if style == .doodle {
            // 塗鴉縮圖是整片格線紙（1.16 靠外層卡片裁 12pt 圓角）；B／C 的卡上沒有外層裁切，
            // 自己裁成和糖果／繪本縮圖一樣的 14pt 圓角。
            // 框和 B／C 一樣大：寬跟卡走、至少 `naturalHeight` 高（B／C 的三列是固定高，
            // 卡窄時框會撐到 88pt）。1.16 的畫面先在 137×88 自然框裡畫好、再等比縮到框寬，
            // 格線紙鋪滿其餘部分——375pt 寬的三張一列每張縮圖只剩約 90pt，直接畫會把
            // 墨框卡擠出縮圖兩側，縮圖也會比旁邊兩張矮。
            Color.clear
                .frame(height: Self.naturalHeight)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(DoodleTheme.legacy(palette).paper)
                .overlay {
                    GeometryReader { geo in
                        VisualStylePreviewCanvas(style: style, palette: palette)
                            .frame(width: Self.naturalWidth, height: Self.naturalHeight)
                            .scaleEffect(Self.fitScale(for: geo.size))
                            .frame(width: geo.size.width, height: geo.size.height)
                    }
                }
                .aspectRatio(137.0 / 100.0, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .accessibilityHidden(true)
        } else {
            VisualStylePreviewCanvas(style: style, palette: palette)
                .aspectRatio(137.0 / 100.0, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .accessibilityHidden(true)
        }
    }
}

/// 縮圖內容：四種風格各畫各的（自然框 137×88 裡的東西）。獨立成 struct：`VisualStylePreview` 的
/// 三條分支都要放一份縮圖，寫成計算屬性的話四種縮圖的完整型別會在 body 型別裡攤三次（手繪塗鴉加回
/// 之後 body 型別巢狀深度 25→32、ModifiedContent 151→255）；struct 只留名字，內容等 SwiftUI 呼叫
/// 它自己的 body 才產生（同 1.17.0 (2) 真機當機修正的拆法）。一樣不讀環境值。
struct VisualStylePreviewCanvas: View {
    let style: VisualStyle
    /// 只有塗鴉縮圖用（照 1.16 色票）；B／C／經典的縮圖是固定色。
    let palette: DoodlePalette

    var body: some View {
        preview
    }

    @ViewBuilder
    private var preview: some View {
        switch style {
        case .doodle:    doodlePreview
        case .candy:     candyPreview
        case .storybook: storybookPreview
        case .classic:   classicPreview
        }
    }

    /// 手繪塗鴉：1.16 ParentStyleSwitcher 的塗鴉縮圖原樣（970e021 :181-205）——格線紙＋4 條淡藍線
    /// （`blue` 0.3、間距 7、上內距 10）＋奶油色墨框卡（56×22、圓角 6、墨框 1.6、硬陰影 offset (1.5, 2)、
    /// 轉 −2°）。顏色讀 `DoodleTheme.legacy(palette)`（1.16 讀環境 theme；縮圖不讀環境值）。
    private var doodlePreview: some View {
        let t = DoodleTheme.legacy(palette)
        let k = VisualStylePreview.legacyScale
        return ZStack {
            t.paper
            VStack(spacing: 7 * k) {
                ForEach(0..<4, id: \.self) { _ in
                    Rectangle()
                        .fill(t.blue.opacity(0.3))
                        .frame(height: 1 * k)
                }
            }
            .padding(.top, 10 * k)
            RoundedRectangle(cornerRadius: 6 * k, style: .continuous)
                .fill(t.cream)
                .overlay(
                    RoundedRectangle(cornerRadius: 6 * k, style: .continuous)
                        .stroke(t.ink, lineWidth: 1.6 * k)
                )
                .background(
                    RoundedRectangle(cornerRadius: 6 * k, style: .continuous)
                        .fill(t.ink)
                        .offset(x: 1.5 * k, y: 2 * k)
                )
                .frame(width: 56 * k, height: 22 * k)
                .rotationEffect(.degrees(-2))
        }
    }

    private var candyPreview: some View {
        VStack(spacing: 5) {
            miniRow(
                fill: Color(hex: "FF9EC4"), border: .white, borderWidth: 3,
                leading: Circle().fill(Color.white).eraseToAny(),
                trailing: nil,
                barColor: Color(hex: "1F2A44"), height: 22
            )
            miniRow(
                fill: .white, border: .white, borderWidth: 3,
                leading: Circle().fill(Color(hex: "FFF1B8")).eraseToAny(),
                trailing: Circle()
                    .fill(Color(hex: "FF9EC4"))
                    .overlay(Circle().strokeBorder(Color.white, lineWidth: 2))
                    .eraseToAny(),
                barColor: Color(hex: "1F2A44"), height: 21
            )
            miniRow(
                fill: Color(hex: "9BE38F"), border: .white, borderWidth: 3,
                leading: Circle().fill(Color.white).eraseToAny(),
                trailing: Circle()
                    .fill(Color.white)
                    .overlay(
                        Image(systemName: "checkmark")
                            .font(.system(size: 8, weight: .black))
                            .foregroundStyle(Color(hex: "1F7A3A"))
                    )
                    .eraseToAny(),
                barColor: Color(hex: "1F2A44"), height: 21
            )
        }
        .padding(7)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(hex: "EAF6FF"))
        )
    }

    private var storybookPreview: some View {
        VStack(spacing: 5) {
            miniRow(
                fill: .clear, border: .clear, borderWidth: 0,
                leading: Circle()
                    .strokeBorder(Color(hex: "FFE1E8"), lineWidth: 3)
                    .overlay(
                        Circle()
                            .trim(from: 0, to: 0.3)
                            .stroke(Color(hex: "FF6B8B"), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    )
                    .eraseToAny(),
                trailing: nil,
                barColor: Color(hex: "2B2438"), height: 22
            )
            miniRow(
                fill: .white, border: Color(hex: "ECE6DC"), borderWidth: 1.2,
                leading: Circle().fill(Color(hex: "E2F7F1")).eraseToAny(),
                trailing: Circle()
                    .fill(Color.white)
                    .overlay(Circle().strokeBorder(Color(hex: "E8486F"), lineWidth: 1.8))
                    .eraseToAny(),
                barColor: Color(hex: "2B2438"), height: 21
            )
            miniRow(
                fill: Color(hex: "FFEDF1"), border: Color(hex: "FFD0DA"), borderWidth: 1.2,
                leading: Circle().fill(Color.white).eraseToAny(),
                trailing: Circle()
                    .fill(Color(hex: "E8486F"))
                    .overlay(
                        Image(systemName: "checkmark")
                            .font(.system(size: 8, weight: .black))
                            .foregroundStyle(Color.white)
                    )
                    .eraseToAny(),
                barColor: Color(hex: "2B2438"), height: 21
            )
        }
        .padding(7)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.white)
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color(hex: "ECE6DC"), lineWidth: 1.5)
                )
        )
        .background(alignment: .top) {
            // 頂部 hero 色帶（C 的招牌）
            UnevenRoundedRectangle(
                topLeadingRadius: 14, bottomLeadingRadius: 12,
                bottomTrailingRadius: 12, topTrailingRadius: 14,
                style: .continuous
            )
            .fill(Color(hex: "FFF3F5"))
            .frame(height: 36)
        }
    }

    /// 經典簡約（家長專用）。系統的群組底色與列底色只差一階，縮圖裡幾乎看不出
    /// 有幾列——補一圈 separator 細框，才看得出是原生清單。
    private var classicPreview: some View {
        VStack(spacing: 6) {
            classicRow(height: 22)
            classicRow(height: 21)
            classicRow(height: 21)
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(.systemGroupedBackground))
        )
    }

    private func classicRow(height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(Color(.secondarySystemGroupedBackground))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color(.separator), lineWidth: 0.8)
            )
            .frame(height: height)
    }

    private func miniRow(
        fill: Color,
        border: Color,
        borderWidth: CGFloat,
        leading: AnyView,
        trailing: AnyView?,
        barColor: Color,
        height: CGFloat
    ) -> some View {
        HStack(spacing: 6) {
            leading
                .frame(width: height * 0.6, height: height * 0.6)
            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                .fill(barColor)
                .frame(height: 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, trailing == nil ? 24 : 8)
            if let trailing {
                trailing
                    .frame(width: height * 0.68, height: height * 0.68)
            }
        }
        .padding(.horizontal, 6)
        .frame(height: height)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(fill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(border, lineWidth: borderWidth)
        )
    }
}

private extension View {
    func eraseToAny() -> AnyView { AnyView(self) }
}
