import SwiftUI

/// iPad 的 PIN 面板：直向上下排列，寬橫向將說明與鍵盤並排。
struct TabletPINEntryContent<Status: View, Footer: View>: View {
    let title: LocalizedStringKey
    var subtitle: String? = nil
    let symbol: String
    let filledCount: Int
    let isDisabled: Bool
    let onDigit: (String) -> Void
    let onDelete: () -> Void
    @ViewBuilder var status: () -> Status
    @ViewBuilder var footer: () -> Footer

    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.doodleTheme) private var theme
    @Environment(\.styleTokens) private var tokens
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .title2) private var headingSize: CGFloat = 28
    @ScaledMetric(relativeTo: .title2) private var classicDigitSize: CGFloat = 34
    @ScaledMetric(relativeTo: .title2) private var doodleDigitSize: CGFloat = 36
    @ScaledMetric(relativeTo: .title3) private var deleteSymbolSize: CGFloat = 27

    private var isClassic: Bool { parentStyle == .classic }
    private var ink: Color { isClassic ? .primary : theme.ink }
    private var secondaryInk: Color { isClassic ? .secondary : theme.inkSoft }
    private var accent: Color {
        if isClassic { return .appPrimary }
        if visualStyle.isLegacyLook { return theme.ink }
        return visualStyle == .candy ? tokens.ringStrong : tokens.button
    }
    private var surface: Color { isClassic ? Color(.secondarySystemGroupedBackground) : theme.paper }
    private var backdrop: Color { isClassic ? .appBackground : theme.bgBase }

    var body: some View {
        GeometryReader { geometry in
            let sideBySide = geometry.size.width >= 760
                && geometry.size.width > geometry.size.height
                && !dynamicTypeSize.isAccessibilitySize
            let panelWidth = min(sideBySide ? 900 : 520, geometry.size.width - 40)
            let keySize = min(
                sideBySide || geometry.size.height >= 760 ? 96.0 : 80.0,
                max(44, (panelWidth - 64 - 40) / 3)
            )

            ScrollView {
                VStack(spacing: 20) {
                    Group {
                        if sideBySide {
                            HStack(spacing: 48) {
                                introduction
                                    .frame(maxWidth: .infinity)
                                keypad(keySize: keySize)
                            }
                        } else {
                            VStack(spacing: 28) {
                                introduction
                                keypad(keySize: keySize)
                            }
                        }
                    }
                    .padding(32)
                    .frame(width: panelWidth)
                    .background(surface, in: RoundedRectangle(cornerRadius: 32, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 32, style: .continuous)
                            .strokeBorder(ink.opacity(0.08), lineWidth: 1)
                    }
                    .shadow(color: ink.opacity(0.06), radius: 24, x: 0, y: 10)

                    footer()
                        .font(.footnote)
                        .foregroundStyle(secondaryInk)
                        .multilineTextAlignment(.center)
                }
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity)
                .frame(minHeight: geometry.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(backdrop)
    }

    private var introduction: some View {
        VStack(spacing: 20) {
            Image(systemName: symbol)
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(accent)
                .frame(width: 76, height: 76)
                .background(accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 24))
                .accessibilityHidden(true)

            VStack(spacing: 10) {
                Text(title)
                    .font(headingFont)
                    .foregroundStyle(ink)
                if let subtitle {
                    Text(subtitle)
                        .font(.body)
                        .foregroundStyle(secondaryInk)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .multilineTextAlignment(.center)

            HStack(spacing: 18) {
                ForEach(0..<4, id: \.self) { index in
                    Circle()
                        .fill(index < filledCount ? accent : .clear)
                        .overlay(Circle().strokeBorder(accent.opacity(0.75), lineWidth: 2))
                        .frame(width: 18, height: 18)
                }
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("已輸入 \(filledCount) 位"))

            status()
                .font(.callout)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var headingFont: Font {
        if isClassic { return .title2.weight(.semibold) }
        let isJapanese = Bundle.main.preferredLocalizations.first?.hasPrefix("ja") ?? false
        let name = DoodleFontFamily.zenMaruBold.rawValue
        if isJapanese, DoodleFontFamily.isRegistered(name) {
            return .custom(name, fixedSize: headingSize)
        }
        return .system(size: headingSize, weight: .heavy, design: .rounded)
    }

    private func keypad(keySize: CGFloat) -> some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.fixed(keySize), spacing: 20), count: 3),
            spacing: 16
        ) {
            ForEach(1...9, id: \.self) { digit in
                digitButton(String(digit), size: keySize)
            }
            Color.clear
                .frame(width: keySize, height: keySize)
                .accessibilityHidden(true)
            digitButton("0", size: keySize)
            Button(action: onDelete) {
                Image(systemName: "delete.left")
                    .font(.system(size: min(deleteSymbolSize, keySize * 0.40), weight: .medium))
                    .frame(width: keySize, height: keySize)
                    .contentShape(RoundedRectangle(cornerRadius: 24))
            }
            .foregroundStyle(secondaryInk)
            .buttonStyle(TabletPINKeyStyle(fill: backdrop, ink: ink))
            .accessibilityLabel(Text("刪除"))
            .disabled(isDisabled || filledCount == 0)
        }
        .frame(width: keySize * 3 + 40)
        .disabled(isDisabled)
    }

    private func digitButton(_ digit: String, size: CGFloat) -> some View {
        Button { onDigit(digit) } label: {
            Text(digit)
                .font(digitFont(keySize: size))
                .foregroundStyle(ink)
                .frame(width: size, height: size)
                .contentShape(RoundedRectangle(cornerRadius: 24))
        }
        .buttonStyle(TabletPINKeyStyle(fill: backdrop, ink: ink))
    }

    private func digitFont(keySize: CGFloat) -> Font {
        // 隨 Dynamic Type 放大，保留按鍵內距；80／96pt 鍵的數字上限為 44／52.8pt。
        let size = min(isClassic ? classicDigitSize : doodleDigitSize, keySize * 0.55)
        if isClassic {
            return .system(size: size, weight: .medium, design: .rounded)
        }
        if DoodleFontFamily.isRegistered(DoodleFontFamily.fredoka.rawValue) {
            // ScaledMetric 已處理縮放，避免 custom(size:) 再放大而超過按鍵上限。
            return .custom(DoodleFontFamily.fredoka.rawValue, fixedSize: size)
        }
        return .system(size: size, weight: .bold, design: .rounded)
    }
}

private struct TabletPINKeyStyle: ButtonStyle {
    let fill: Color
    let ink: Color
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                configuration.isPressed ? ink.opacity(0.12) : fill,
                in: RoundedRectangle(cornerRadius: 24, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .strokeBorder(ink.opacity(configuration.isPressed ? 0.20 : 0.06), lineWidth: 1)
            }
            .opacity(isEnabled ? 1 : 0.4)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: configuration.isPressed)
    }
}
