import SwiftUI
import SwiftData

// MARK: - 1.11 語音日記：詳情頁
//
// 日期＋心情星寶＋拍立得照片（直排、點一下放大看）＋全文＋
// 播放列（播放/暫停＋進度）；toolbar 選單「刪掉這篇」紅色確認
// （「刪掉就找不回來了喔」）。

struct DiaryDetailView: View {
    let entry: DiaryEntry

    @Environment(\.doodleTheme) private var theme
    /// 1.17 第 5 批：B／C 拿掉墨框、墨色硬陰影、旋轉與格線紙（§3、§5.2）；
    /// `.classic` 是 1.16 手繪 A 原樣（小孩實際上只會是 B／C）。
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @State private var player = DiaryAudioPlayer()
    @State private var confirmDelete = false
    /// 放大看的照片（fullScreenCover）。
    @State private var zoomedPhoto: IdentifiablePhoto?

    struct IdentifiablePhoto: Identifiable {
        let id = UUID()
        let image: UIImage
    }

    var body: some View {
        ZStack {
            DoodleAtmosphere()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    // 日期＋心情
                    HStack {
                        DoodlePill(
                            label: DiaryEntryCard.dayLabel(for: entry.createdAt),
                            fill: theme.creamDeep
                        )
                        Spacer()
                        if let mood = entry.moodKind {
                            HStack(spacing: 6) {
                                // §2.3：B 星寶 −6°、C 不轉。
                                MascotView(mood: mood.mascotMood, size: 44, breathing: false)
                                    .rotationEffect(.degrees(isStyled ? (visualStyle == .candy ? -6 : 0) : 6))
                                Text(mood.displayName)
                                    .font(isStyled ? .styleBody(visualStyle == .candy ? 15 : 14) : .doodleHandwrite(15))
                                    .foregroundStyle(isStyled ? tokens.inkSoft : theme.inkSoft)
                            }
                        }
                    }
                    .padding(.top, 6)

                    // 播放列（1.13：用 audioDuration 判斷有無原聲——`audioData != nil`
                    // 會把整份 externalStorage blob 載進來，點播放時才讀）
                    if entry.audioDuration > 0 {
                        playbackCard
                    }

                    // 全文
                    textCard

                    // 照片直排
                    if !entry.photos.isEmpty {
                        photoColumn
                    }

                    Color.clear.frame(height: 30)
                }
                .padding(.horizontal, 20)
            }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button(role: .destructive) {
                        confirmDelete = true
                    } label: {
                        Label("刪掉這篇", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .foregroundStyle(theme.ink)
                }
            }
        }
        .confirmationDialog("要刪掉這篇日記嗎？", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("刪掉這篇", role: .destructive) { deleteEntry() }
            Button("留著", role: .cancel) {}
        } message: {
            Text("刪掉就找不回來了喔。")
        }
        .fullScreenCover(item: $zoomedPhoto) { photo in
            DiaryPhotoZoomView(image: photo.image) { zoomedPhoto = nil }
        }
        .onDisappear { player.stop() }
        // 1.11 修復批：播放失敗不再靜默——溫和錯誤卡（三入口一致）。
        .diaryPlaybackErrorPresenter(player)
    }

    private var isStyled: Bool { visualStyle != .classic }

    // MARK: 播放列

    @ViewBuilder
    private var playbackCard: some View {
        if isStyled {
            styledPlaybackCard
        } else {
            legacyPlaybackCard
        }
    }

    /// 1.17 B／C：主要動作圓鈕（B 糖果色＋白邊、C 白底＋按鈕色框）、進度條用
    /// 進度環同一組色（B `ringTrack`／`ringStrong`、C `track`／`vivid`），沒有墨框。
    private var styledPlaybackCard: some View {
        let candy = visualStyle == .candy
        return DoodleCard {
            HStack(spacing: 12) {
                Button {
                    if let data = entry.audioData { player.togglePlay(data: data) }
                } label: {
                    StyleCircleFace(
                        systemName: player.isPlaying ? "pause.fill" : "play.fill",
                        kind: .prominent,
                        diameter: 48,
                        iconSize: 18
                    )
                }
                .buttonStyle(StylePressScaleButtonStyle())
                .accessibilityLabel(player.isPlaying ? String(localized: "暫停") : String(localized: "播放我的聲音"))

                VStack(alignment: .leading, spacing: 8) {
                    Text("我的聲音")
                        .font(.styleTitle(candy ? 15 : 14))
                        .foregroundStyle(tokens.ink)
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(candy ? tokens.ringTrack : tokens.track)
                            Capsule()
                                .fill(candy ? tokens.ringStrong : tokens.vivid)
                                .frame(width: max(8, geo.size.width * player.progress))
                                .opacity(player.progress > 0 ? 1 : 0)
                        }
                    }
                    .frame(height: 8)
                }

                Text(player.isPlaying || player.currentTime > 0
                     ? player.currentTime.diaryClockString
                     : entry.audioDuration.diaryClockString)
                    .font(.styleNumber(candy ? 15 : 14))
                    .foregroundStyle(tokens.inkSoft)
                    .monospacedDigit()
            }
            .padding(12)
        }
    }

    /// 1.16 原樣。
    private var legacyPlaybackCard: some View {
        DoodleCard(tilt: 0.5) {
            HStack(spacing: 12) {
                Button {
                    if let data = entry.audioData { player.togglePlay(data: data) }
                } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 18, weight: .heavy))
                        .foregroundStyle(theme.ink)
                        .frame(width: 46, height: 46)
                        .background(Circle().fill(theme.primary))
                        .overlay(Circle().stroke(theme.ink, lineWidth: 3))
                        .background(Circle().fill(theme.ink).offset(x: 2, y: 2))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(player.isPlaying ? String(localized: "暫停") : String(localized: "播放我的聲音"))

                VStack(alignment: .leading, spacing: 6) {
                    Text("我的聲音")
                        .font(.doodleHandwrite(15))
                        .foregroundStyle(theme.ink)
                    // 進度條（手繪膠囊）
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(theme.cream)
                                .overlay(Capsule().stroke(theme.ink, lineWidth: 2))
                            Capsule()
                                .fill(theme.primary)
                                .frame(width: max(10, geo.size.width * player.progress))
                                .overlay(Capsule().stroke(theme.ink, lineWidth: 2))
                                .opacity(player.progress > 0 ? 1 : 0)
                        }
                    }
                    .frame(height: 12)
                }

                Text(player.isPlaying || player.currentTime > 0
                     ? player.currentTime.diaryClockString
                     : entry.audioDuration.diaryClockString)
                    .font(.doodleHandwrite(14))
                    .foregroundStyle(theme.inkSoft)
                    .monospacedDigit()
            }
            .padding(13)
        }
    }

    // MARK: 全文

    @ViewBuilder
    private var textCard: some View {
        if isStyled {
            styledTextCard
        } else {
            legacyTextCard
        }
    }

    /// 1.17 B／C：一般卡片（B 白卡＋白邊＋藍柔影、C 白卡＋1.5pt 邊），拿掉格線紙、
    /// 墨框、墨色硬陰影與 −0.5° 旋轉。
    private var styledTextCard: some View {
        let candy = visualStyle == .candy
        return Group {
            if entry.text.isEmpty {
                Text("這篇日記是用聽的——按播放聽我說")
                    .font(.styleBody(candy ? 15 : 14))
                    .foregroundStyle(tokens.inkSoft)
            } else {
                Text(entry.text)
                    .font(.styleBody(candy ? 16 : 15))
                    .foregroundStyle(tokens.ink)
                    .lineSpacing(7)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .doodleCardStyle()
    }

    /// 1.16 原樣。
    private var legacyTextCard: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(theme.paper)
            RuledPaperBackground(spacing: 26)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))

            Group {
                if entry.text.isEmpty {
                    Text("這篇日記是用聽的——按播放聽我說")
                        .font(.doodleBody(15))
                        .foregroundStyle(theme.inkSoft)
                        .italic()
                } else {
                    Text(entry.text)
                        .font(.doodleBody(16))
                        .foregroundStyle(theme.ink)
                        .lineSpacing(7)
                }
            }
            .padding(16)
        }
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(theme.ink, lineWidth: 2.5)
        )
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(theme.ink)
                .offset(x: 3, y: 4)
        )
        .rotationEffect(.degrees(-0.5))
    }

    // MARK: 照片直排（可放大看）

    private var photoColumn: some View {
        VStack(spacing: 22) {
            ForEach(Array(entry.photos.enumerated()), id: \.offset) { index, data in
                if let image = UIImage(data: data) {
                    Button {
                        zoomedPhoto = IdentifiablePhoto(image: image)
                    } label: {
                        DiaryPolaroid(
                            image: image,
                            width: 230,
                            tilt: index.isMultiple(of: 2) ? -1.5 : 1.8
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("放大看照片")
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 8)
    }

    // MARK: 刪除

    private func deleteEntry() {
        player.stop()
        modelContext.delete(entry)
        try? modelContext.save()
        dismiss()
    }
}

// MARK: - 照片放大 viewer

/// 全螢幕看單張照片：ink 壓暗底、點一下或右上 X 關閉。
struct DiaryPhotoZoomView: View {
    let image: UIImage
    let onClose: () -> Void

    @Environment(\.doodleTheme) private var theme
    @Environment(\.visualStyle) private var visualStyle

    var body: some View {
        ZStack(alignment: .topTrailing) {
            theme.ink.opacity(0.96).ignoresSafeArea()

            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .padding(18)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onTapGesture { onClose() }

            if visualStyle == .classic {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .heavy))
                        .foregroundStyle(theme.ink)
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(theme.paper))
                        .overlay(Circle().stroke(theme.ink, lineWidth: 2.5))
                }
                .buttonStyle(.plain)
                .padding(.trailing, 20)
                .padding(.top, 12)
                .accessibilityLabel("關閉")
            } else {
                // 1.17 B／C：內容區的頂列圓鈕（B 48pt 白圓＋藍柔影、C 44pt 白圓＋細邊）。
                DoodleNavCircleButton(systemName: "xmark", accessibility: String(localized: "關閉"), hitSize: 44) {
                    onClose()
                }
                .padding(.trailing, 20)
                .padding(.top, 12)
            }
        }
    }
}
