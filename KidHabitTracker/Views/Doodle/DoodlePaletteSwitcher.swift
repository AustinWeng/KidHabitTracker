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

            HStack(spacing: 12) {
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

                Text("\(palette.emoji) \(palette.displayName)")
                    .parentFont(.doodleBody(13))
                    .parentInk()
            }
            .padding(6)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 1.17 畫面風格切換卡（DESIGN_1.17_STYLES.md §3「ParentStyleSwitcher」、§4.4）

/// 「畫面風格」預覽卡。小孩的「我的」頁給兩張（糖果貼紙／清爽繪本），
/// 家長設定 → 外觀給三張（多一張經典簡約，第 4 批接上）。
///
/// 選中樣式：B＝白底＋4pt 墨框＋墨色「使用中」膠囊；C＝主題 `tint` 底＋2.5pt
/// `button` 框＋`tint` 膠囊裡放 `button` 色小圓勾＋`text` 色「使用中」。
/// 切換即時生效（寫 `visualStyle.<ownerID>`）並給一次輕觸覺回饋。
struct VisualStyleSwitcher: View {
    /// 這個人可以選的風格。預設是小孩的兩張；家長端傳 `VisualStyle.parentChoices`。
    var choices: [VisualStyle] = VisualStyle.childChoices
    var title: LocalizedStringKey = "畫面風格"
    /// 標題右側的說明（小孩：「只會改變你的畫面」）。三張卡時右側放不下，
    /// 家長端改用 `footnote` 把同一句話放在卡片下方。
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
    /// 三張卡並排時每張只剩約 104pt，字級要跟著降一階。
    private var compact: Bool { choices.count > 2 }

    var body: some View {
        if parentStyle == .classic {
            legacyBody
        } else {
            styledBody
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

            HStack(spacing: compact ? 8 : 12) {
                ForEach(choices) { style in
                    tile(style)
                }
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
                VisualStylePreview(style: style)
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

    // MARK: 經典簡約（1.8 ParentStyleSwitcher 的原生樣子，改成三選一）

    private var legacyBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .parentFont(.doodleHeadline())
                .parentInk()
                .scribbleUnderline()

            HStack(spacing: 12) {
                ForEach(choices) { style in
                    legacyTile(style)
                }
            }

            if let footnote {
                Text(footnote)
                    .parentFont(.doodleBody(12))
                    .parentInkSoft()
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle()
    }

    @ViewBuilder
    private func legacyTile(_ style: VisualStyle) -> some View {
        let selected = manager.style == style

        Button {
            guard manager.style != style else { return }
            manager.chooseStyle(style)
            let haptic = UIImpactFeedbackGenerator(style: .light)
            haptic.impactOccurred()
        } label: {
            VStack(spacing: 6) {
                VisualStylePreview(style: style, fixedHeight: 50)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(
                                selected ? theme.primary : Color(.separator),
                                lineWidth: selected ? 3.5 : 2
                            )
                    )
                    .overlay(alignment: .topTrailing) {
                        if selected {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 18, weight: .bold))
                                .foregroundStyle(Color.white, theme.primary)
                                .offset(x: 6, y: -6)
                        }
                    }

                Text(style.displayName)
                    .parentFont(.doodleBody(13))
                    .parentInk()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity)
            .padding(6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(style.displayName)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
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

/// 兩張風格卡上的縮圖：用同一組「進度卡＋待完成列＋已完成列」把兩種風格的
/// 底色、描邊與完成徽章畫法講清楚（對應設計稿 B-me／C-me 的 137×100 SVG）。
/// 這裡不讀環境值——縮圖要畫的是「那個風格長什麼樣」，不是目前的風格。
struct VisualStylePreview: View {
    let style: VisualStyle
    /// 縮圖的固定高度。內容的三列高度是寫死的（自然高 `naturalHeight`），
    /// 直接套 `.frame(height:)` 會把上下兩列切掉——所以改成等比縮放後再量尺寸。
    /// nil＝照容器寬度等比放（B／C 的切換卡）。
    var fixedHeight: CGFloat? = nil

    /// 內容的自然尺寸：設計稿的 137×100 SVG，三列 22＋21＋21、間距 5×2、內距 7×2。
    private static let naturalWidth: CGFloat = 137
    private static let naturalHeight: CGFloat = 88

    var body: some View {
        if let fixedHeight {
            let scale = fixedHeight / Self.naturalHeight
            preview
                .frame(width: Self.naturalWidth, height: Self.naturalHeight)
                .scaleEffect(scale)
                .frame(width: Self.naturalWidth * scale, height: fixedHeight)
                .accessibilityHidden(true)
        } else {
            preview
                .aspectRatio(137.0 / 100.0, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private var preview: some View {
        switch style {
        case .candy:     candyPreview
        case .storybook: storybookPreview
        // 手繪塗鴉專屬的 1.16 預覽卡（格線紙＋奶油色墨框卡）另補；補上前先借用經典簡約的預覽。
        case .classic, .doodle: classicPreview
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
