#if DEBUG
import SwiftUI
import SwiftData

/// 1.17 第 2 批驗收用的元件型錄（只在 DEBUG 編進去，Release 不存在）。
///
/// 表單、PIN 鍵盤、圖示格這些元件只出現在 sheet 裡，`simctl` 只能截圖不能點，
/// 所以把第 2 批的共用元件集中在三頁，讓截圖可以逐風格、逐主題色對照規格：
///
///   -screenshotGallery=1|2|3            第幾頁（1 標籤與按鈕、2 表單與列、3 角色與鍵盤）
///   -screenshotGallery=4                 第 5 批的 B／C 共用小元件（StyleComponents.swift）
///   -screenshotGallery=5|6|7|8|9         第 5 批的整頁（5 本週總覽、6 月曆紀錄、7 家長 PIN、
///                                        8 家長 PIN 閘門、9 日記詳情）；要先用 -screenshotMode
///                                        啟動過一次讓 demo 資料落地（型錄會換掉 ContentView，
///                                        不會自己種資料）
///   -screenshotGalleryStyle=candy|storybook|classic   畫面風格（預設 candy）
///   -screenshotGalleryParentClassic      另外注入 `\.parentUIStyle = .classic`
///                                        （看 1.8 經典簡約的原生分支；不加就是 1.16 手繪 A）
///   -screenshotPalette=pink|blue|green|purple        主題色（沿用 ThemeManager 的掛鉤）
///
/// 型錄裡的字一律 `verbatim`，不進 Localizable.xcstrings。
struct DoodleComponentGallery: View {
    let page: Int
    let style: VisualStyle
    let palette: DoodlePalette
    let parentClassic: Bool

    /// 有 `-screenshotGallery=` 才回傳設定；DoodleThemeHost 用它決定要不要換掉整個 App。
    static var requested: DoodleComponentGallery? {
        let args = ProcessInfo.processInfo.arguments
        guard let pageArg = value("-screenshotGallery=", in: args), let page = Int(pageArg) else {
            return nil
        }
        let style = value("-screenshotGalleryStyle=", in: args).flatMap(VisualStyle.init(rawValue:)) ?? .candy
        let palette = value("-screenshotPalette=", in: args).flatMap(DoodlePalette.init(rawValue:)) ?? .pink
        return DoodleComponentGallery(
            page: page,
            style: style,
            palette: palette,
            parentClassic: args.contains("-screenshotGalleryParentClassic")
        )
    }

    private static func value(_ prefix: String, in args: [String]) -> String? {
        args.first(where: { $0.hasPrefix(prefix) }).map { String($0.dropFirst(prefix.count)) }
    }

    var body: some View {
        Group {
            if page >= 5 {
                GalleryFullPage(page: page)
            } else {
                NavigationStack {
                    GalleryPage(page: page)
                        .navigationTitle(Text(verbatim: "Gallery \(page)"))
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                DoodleNavCircleButton(systemName: "arrow.left", accessibility: "back") {}
                            }
                            ToolbarItem(placement: .topBarTrailing) {
                                if page == 4 {
                                    // 停用的導覽列「+」（成長紀錄沒有小孩、旅行資料打不開時），
                                    // 和兩頁同一套寫法：B／C 實色停用樣式、經典簡約兩條路 40% 半透明。
                                    DoodleNavCircleButton(systemName: "plus", accessibility: "add") {}
                                        .disabled(true)
                                        .classicDisabledOpacity(true, 0.4)
                                } else {
                                    DoodleToolbarTextButton(text: "儲存", fill: DoodleTheme.resolve(style: style, palette: palette).gold) {}
                                }
                            }
                        }
                        .parentToolbarBackground()
                }
            }
        }
        .environment(\.visualStyle, style)
        .environment(\.doodleTheme, DoodleTheme.resolve(style: style, palette: palette))
        .environment(\.styleTokens, StyleTokens.resolve(style: style, palette: palette))
        .environment(\.doodlePalette, palette)
        .environment(\.parentUIStyle, parentClassic ? .classic : .doodle)
    }
}

private struct GalleryPage: View {
    let page: Int
    @Environment(\.doodleTheme) private var theme
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.doodlePalette) private var palette
    @State private var segment = 0
    @State private var menuValue = 1
    @State private var field = "刷牙"

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(verbatim: "\(visualStyle.rawValue) · \(palette.rawValue) · parent \(parentStyle.rawValue)")
                    .font(.caption.monospaced())
                    .foregroundStyle(theme.inkSoft)
                switch page {
                case 2: formsPage
                case 3: characterPage
                case 4: batch5Page
                default: chipsPage
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .background { DoodlePaperBackground() }
    }

    // MARK: 第 1 頁：膠囊、貼紙、圖示章、動作鈕、工具列鈕、圓鈕、分段

    private var chipsPage: some View {
        VStack(alignment: .leading, spacing: 14) {
            label("DoodlePill")
            HStack(spacing: 6) {
                DoodlePill(label: "8 歲")
                DoodlePill(label: "42", icon: "star.fill")
                DoodlePill(label: "日記 3 篇", icon: "book.fill", fill: theme.blue)
                DoodlePill(label: "全部", fill: theme.creamDeep, font: .doodleHandwrite(13))
            }
            HStack(spacing: 6) {
                DoodlePill(label: "7", icon: "flame.fill", fill: theme.orange)
                DoodlePill(label: "移除", icon: "trash", fill: theme.red)
                DoodlePill(label: "建立者", fill: theme.gold, font: .doodleHandwrite(12))
                DoodlePill(label: "同步中", fill: theme.blue.opacity(0.55))
            }

            label("DoodleStickerChip")
            HStack(spacing: 6) {
                DoodleStickerChip(text: "身高 P50", tilt: -1.2)
                DoodleStickerChip(text: "補救中 1", fill: theme.lime, textColor: theme.ink, tilt: -1.2)
                DoodleStickerChip(text: "東京", fill: theme.gold, textColor: theme.ink, tilt: 1)
                DoodleStickerChip(text: "體重 —", fill: theme.paper, textColor: theme.inkSoft)
            }
            HStack(spacing: 6) {
                DoodleStickerChip(text: "已兌換", fill: theme.green, textColor: theme.ink, font: .doodleHandwrite(12))
                DoodleStickerChip(text: "選中原因", fill: theme.primary)
            }

            label("DoodleIconBadge")
            HStack(spacing: 10) {
                DoodleIconBadge(systemName: "gift.fill")
                DoodleIconBadge(systemName: "person.badge.clock.fill", tint: theme.ink, fill: theme.orange.opacity(0.45), size: 36)
                DoodleIconBadge(systemName: "star.fill", tint: theme.primary, fill: .white, size: 34)
                DoodleIconBadge(systemName: "calendar", tint: theme.ink, fill: theme.creamDeep, size: 36)
                DoodleIconBadge(systemName: "trash.fill", tint: theme.ink, fill: theme.red.opacity(0.65), size: 56)
            }

            label("DoodleActionLabel")
            HStack(spacing: 8) {
                Button {} label: { DoodleActionLabel(text: "退回", fill: theme.red) }
                    .buttonStyle(.borderless)
                Button {} label: { DoodleActionLabel(text: "部分", fill: theme.orange) }
                    .buttonStyle(.borderless)
                Button {} label: { DoodleActionLabel(text: "通過", fill: theme.green) }
                    .buttonStyle(.borderless)
            }
            Button {} label: { DoodleActionLabel(text: "分享備份檔", fill: theme.green) }
                .buttonStyle(.borderless)
            // 停用：同「拒絕」反灰（.borderless）與日記匯出沒選小孩（.plain／B／C 縮放）的寫法。
            HStack(spacing: 8) {
                Button {} label: { DoodleActionLabel(text: "拒絕", fill: theme.red) }
                    .buttonStyle(.borderless)
                    .disabled(true)
                    .classicDisabledOpacity(true, 0.4)
                DiaryExportActionButton(title: "匯出日記", disabled: true) {}
            }

            label("DoodleToolbarTextButton")
            HStack(spacing: 8) {
                DoodleToolbarTextButton(text: "取消") {}
                DoodleToolbarTextButton(text: "儲存", fill: theme.gold) {}
                DoodleToolbarTextButton(text: "確定退回", fill: theme.red) {}
                DoodleToolbarTextButton(text: "重新上架", fill: theme.green) {}
            }
            HStack(spacing: 8) {
                DoodleToolbarTextButton(text: "取消") {}.disabled(true)
                DoodleToolbarTextButton(text: "儲存", fill: theme.gold) {}.disabled(true)
            }

            label("DoodleNavCircleButton（內容區；導覽列的看頂列）")
            HStack(spacing: 12) {
                DoodleNavCircleButton(systemName: "plus", accessibility: "add", hitSize: 44) {}
                DoodleNavCircleButton(systemName: "xmark", accessibility: "close", hitSize: 44) {}
            }
        }
    }

    // MARK: 第 2 頁：表單卡、輸入框、圖示格、選單列、設定列、分隔線、List 列

    private var formsPage: some View {
        VStack(alignment: .leading, spacing: 14) {
            label("DoodleSegmentedPicker")
            DoodleSegmentedPicker(
                options: [(value: 0, label: "身高"), (value: 1, label: "體重"), (value: 2, label: "BMI")],
                selection: $segment
            )

            DoodleFormCard(title: "任務資訊") {
                TextField(text: $field) { Text(verbatim: "任務名稱") }
                    .doodleFieldBox(fill: theme.paper)
                DoodleMenuPickerRow(label: "星星") {
                    Picker(selection: $menuValue) {
                        ForEach(1...3, id: \.self) { Text(verbatim: "\($0) 顆").tag($0) }
                    } label: { Text(verbatim: "星星") }
                }
            }

            DoodleFormCard(title: "圖示", background: theme.paper) {
                HStack(spacing: 10) {
                    DoodleIconPickerCell(systemName: "star.fill", isSelected: true)
                    DoodleIconPickerCell(systemName: "book.fill", isSelected: false)
                    DoodleIconPickerCell(systemName: "gift.fill", isSelected: false)
                    DoodleIconPickerCell(systemName: "crown.fill", isSelected: true, size: 44)
                    DoodleIconPickerCell(systemName: "leaf.fill", isSelected: false, size: 44)
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                DoodleSectionHeader(text: "帳號")
                DoodleSettingsRow(icon: "person.fill", title: "家長名稱", subtitle: "媽媽") {
                    Image(systemName: "chevron.right").foregroundStyle(theme.inkSoft)
                }
                DoodleDashedLine()
                DoodleSettingsRow(icon: "trash.fill", iconFill: theme.red.opacity(0.5), title: "刪除整個家庭", isDestructive: true) {
                    EmptyView()
                }
                DoodleSectionFooter(text: "只改變你自己的畫面")
            }
            .padding(16)
            .doodleCardStyle()

            List {
                ForEach(0..<2, id: \.self) { i in
                    HStack {
                        DoodleIconBadge(systemName: i == 0 ? "sun.max.fill" : "moon.fill", tint: theme.ink, fill: theme.yellow, size: 34)
                        Text(verbatim: i == 0 ? "刷牙" : "整理書包")
                        Spacer()
                    }
                    .padding(12)
                    .doodleCardStyle()
                    .doodleListRow()
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollDisabled(true)
            .frame(height: 170)
        }
    }

    // MARK: 第 3 頁：星寶、對話框、進度環、塗痕、PIN 鍵

    private var characterPage: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                MascotView(mood: .happy, size: 64, breathing: false)
                MascotView(mood: .cheer, size: 64, breathing: false)
                MascotView(mood: .thinking, size: 64, breathing: false)
                MascotView(mood: .listening, size: 64, breathing: false)
                MascotView(mood: .moodSad, size: 52, breathing: false)
            }
            HStack(spacing: 12) {
                MascotView(mood: .happy, size: 96, breathing: false)
                DoodleSpeechBubble(tailPosition: .leading) {
                    Text(verbatim: "嗨！我是星寶")
                        .font(.styleTitle(17))
                        .foregroundStyle(theme.ink)
                }
            }
            HStack(spacing: 16) {
                DoodleProgressRing(progress: 0.33, size: 76, lineWidth: 9, disc: true)
                DoodleProgressRing(progress: 1.0, size: 80, lineWidth: 11)
                VStack(alignment: .leading, spacing: 14) {
                    Text(verbatim: "今天的任務")
                        .font(.styleHeadline(20))
                        .foregroundStyle(theme.ink)
                        .scribbleUnderline()
                    Text(verbatim: "獎勵商店")
                        .font(.styleDisplay(24))
                        .foregroundStyle(theme.ink)
                        .highlighterMark()
                }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(80), spacing: 12), count: 3), spacing: 12) {
                ForEach(["1", "2", "3", "0", "⌫"], id: \.self) { key in
                    DoodlePINPadKey(label: key) {}
                }
                DoodlePINPadKey(label: "9") {}.disabled(true)
            }
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: 第 4 頁：第 5 批的 B／C 共用小元件

    @State private var moodPicked = 1
    @State private var dayPicked: Set<Int> = [2, 4]

    private var batch5Page: some View {
        VStack(alignment: .leading, spacing: 14) {
            label("StyleCircleFace（prominent／plain／停用）")
            HStack(spacing: 12) {
                StyleCircleFace(systemName: "play.fill", kind: .prominent, diameter: 48, iconSize: 18)
                StyleCircleFace(kind: .prominent, diameter: 60) { DiaryMicIcon(size: 26) }
                StyleCircleFace(systemName: "chevron.left", diameter: 44, iconSize: 16)
                StyleCircleFace(systemName: "minus", diameter: 36, iconSize: 14)
                StyleCircleFace(systemName: "chevron.right", diameter: 44, iconSize: 16).disabled(true)
                StyleCircleFace(systemName: "xmark", diameter: 24, iconSize: 10)
            }

            label("StyleChipFace＋DiaryPlayPillFace")
            HStack(spacing: 8) {
                StyleChipFace(verbatim: "打開設定")
                StyleChipFace(verbatim: "改判通過", kind: .positive)
                StyleChipFace(verbatim: "移除", kind: .negative)
                StyleChipFace(verbatim: "再說一次", icon: "arrow.counterclockwise")
            }
            HStack(spacing: 8) {
                DiaryPlayPillFace(isPlaying: false, duration: "0:41")
                DiaryPlayPillFace(isPlaying: true, duration: "0:12", label: "我的聲音")
            }

            label("styleSelectable（心情格、星期圓）")
            HStack(spacing: 10) {
                ForEach(0..<3, id: \.self) { i in
                    MascotView(mood: i == 0 ? .happy : (i == 1 ? .cheer : .thinking), size: 40, breathing: false)
                        .padding(5)
                        .styleSelectable(RoundedRectangle(cornerRadius: 16, style: .continuous), isSelected: i == moodPicked)
                }
                Spacer()
            }
            WeekdayPickerView(selectedDays: $dayPicked)

            label("StyleAddTile／DiaryPolaroid／照片框")
            HStack(spacing: 14) {
                StyleAddTile()
                    .frame(width: 68, height: 68)
                StyleAddTile(systemName: nil)
                    .frame(width: 68, height: 68)
                DiaryPolaroid(image: Self.demoImage, width: 72, tilt: -2)
                Image(uiImage: Self.demoImage)
                    .resizable()
                    .frame(width: 56, height: 56)
                    .modifier(DoodlePhotoFrame(shape: RoundedRectangle(cornerRadius: 10, style: .continuous), legacyLineWidth: 2))
            }

            label("PIN 圓點（StylePINDots／DoodlePINDotsRow）＋狀態點＋頭像底圈")
            HStack(spacing: 18) {
                StylePINDots(filledCount: 2)
                DoodlePINDotsRow(filledCount: 3, legacyFill: theme.primary, danger: true)
            }
            HStack(spacing: 14) {
                DoodleStatusDot(isOK: true)
                DoodleStatusDot(isOK: false)
                Image(systemName: "figure.child")
                    .frame(width: 34, height: 34)
                    .doodleAvatarRing()
                TravelStampView(name: "沖繩", dateText: "2025.07", size: 88, gold: true)
                TravelStampView(name: "首里城", dateText: nil, size: 56)
                TravelPhotoPin(thumbnail: nil, count: 3)
                TravelPhotoPin(thumbnail: Self.demoImage, count: nil)
            }

            label("AgreementStepButton／停用的 DoodleButtonStyle")
            HStack(spacing: 12) {
                AgreementStepButton(systemName: "minus") {}
                AgreementStepButton(systemName: "plus") {}.disabled(true)
                Button {} label: { Text(verbatim: "儲存") }
                    .buttonStyle(.doodle(.primary))
                    .disabled(true)
                Button {} label: { Text(verbatim: "刪除") }
                    .buttonStyle(.doodle(.danger))
                    .disabled(true)
            }

            label("停用：DoodleNavCircleButton（內容區）／播放膠囊／設定列")
            HStack(spacing: 12) {
                DoodleNavCircleButton(systemName: "plus", accessibility: "add", hitSize: 44) {}
                    .disabled(true)
                    .classicDisabledOpacity(true, 0.4)
                DiaryPlaybackPill(audioData: nil, duration: 41, label: "我的聲音")
            }
            DoodleSettingsRow(icon: "airplane.departure", title: "旅行回憶家庭共享", subtitle: "iCloud 關閉時") {
                EmptyView()
            }
            .disabled(true)
        }
    }

    /// 型錄用的漸層小圖（程式畫，不放檔案）。
    private static let demoImage: UIImage = {
        let size = CGSize(width: 120, height: 120)
        return UIGraphicsImageRenderer(size: size).image { ctx in
            let colors = [UIColor.systemTeal.cgColor, UIColor.systemYellow.cgColor]
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: [0, 1]) {
                ctx.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 120, y: 120), options: [])
            }
        }
    }()

    private func label(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.caption.weight(.bold).monospaced())
            .foregroundStyle(theme.inkSoft)
    }
}

/// 第 5 批的整頁（5 本週總覽、6 月曆紀錄、7 家長 PIN、8 家長 PIN 閘門、9 日記詳情）。
/// 資料來自 -screenshotMode 種好的 demo 家庭（store 在磁碟上，換成型錄啟動時還在）。
private struct GalleryFullPage: View {
    let page: Int
    @Query private var families: [Family]
    @Query private var profiles: [UserProfile]
    @Query(sort: \DiaryEntry.createdAt, order: .reverse) private var entries: [DiaryEntry]

    var body: some View {
        switch page {
        case 5:
            NavigationStack { WeeklySummaryView(childFilter: nil) }
        case 6:
            NavigationStack { MonthlySummaryView(childFilter: nil) }
        case 7:
            if let family = families.primary, let parent = profiles.first(where: { $0.role == .parent }) {
                PINEntryView(family: family, parent: parent)
            } else {
                missingData
            }
        case 8:
            if let family = families.primary {
                ParentPINGateSheet(family: family, onVerified: {})
            } else {
                missingData
            }
        case 9:
            if let entry = entries.first {
                NavigationStack { DiaryDetailView(entry: entry) }
            } else {
                missingData
            }
        default:
            missingData
        }
    }

    private var missingData: some View {
        Text(verbatim: "沒有 demo 資料：先用 -screenshotMode 啟動一次")
            .padding()
    }
}
#endif
