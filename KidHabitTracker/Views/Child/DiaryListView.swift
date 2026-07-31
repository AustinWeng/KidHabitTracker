import SwiftUI
import SwiftData

// MARK: - 1.11 語音日記：日記 tab（列表／空狀態）
//
// 設計正本：diary-page.html（「日記 tab・空狀態」與「日記 tab・日記本」
// 兩個 stage）。視覺鐵則：全走 Doodle 語彙 —— DoodleCard 交錯微歪、
// DoodlePill 日期、蠟筆底線標題、心情星寶角標、拍立得縮圖、
// FAB/CTA＝palette 主色手繪麥克風。

struct DiaryListView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.doodleTheme) private var theme
    @Environment(\.modelContext) private var modelContext
    @Query private var allProfiles: [UserProfile]
    /// 直查全部日記再按小孩過濾（同 TodayView 查 PenaltyRecord 慣例）；
    /// 新增／刪除由 @Query 即時重發。
    @Query(sort: \DiaryEntry.createdAt, order: .reverse) private var allEntries: [DiaryEntry]

    /// 錄音流程 fullScreenCover（權限 → 錄音 → 完成編輯）。
    @State private var showCaptureFlow = false
    @State private var path = NavigationPath()
    /// 列表共用播放器：一次只播一張卡的原聲。
    @State private var player = DiaryAudioPlayer()
    @State private var playingEntryID: UUID?

    private var child: UserProfile? {
        guard let id = appState.currentProfile?.id else { return nil }
        return allProfiles.first { $0.id == id }
    }

    /// 這個小孩的日記，新 → 舊（日記所屬日＝createdAt 當天）。
    private var entries: [DiaryEntry] {
        guard let childId = child?.id else { return [] }
        return allEntries.filter { $0.child?.id == childId }
    }

    var body: some View {
        NavigationStack(path: $path) {
            ZStack(alignment: .bottomTrailing) {
                DoodleAtmosphere()

                if entries.isEmpty {
                    emptyState
                } else {
                    entryList
                }

                // 錄音 FAB（有內容時）：palette 主色手繪麥克風、微歪
                if !entries.isEmpty {
                    fabButton
                        .padding(.trailing, 20)
                        .padding(.bottom, 24)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: DiaryEntry.self) { entry in
                DiaryDetailView(entry: entry)
            }
            .fullScreenCover(isPresented: $showCaptureFlow) {
                DiaryCaptureFlowView(child: child)
            }
            .onDisappear {
                player.stop()
                playingEntryID = nil
            }
            // 1.11 修復批：播放失敗不再靜默——溫和錯誤卡（三入口一致）。
            .diaryPlaybackErrorPresenter(player)
            .onAppear {
                #if DEBUG
                // -screenshotDiary=record/compose：list 模式只需要人在日記
                // tab（KidHabitTrackerApp 已切好身分＋tab），錄音／編輯畫面
                // 由 capture flow 依鉤子直接呈現。
                let args = ProcessInfo.processInfo.arguments
                if let arg = args.first(where: { $0.hasPrefix("-screenshotDiary=") }) {
                    let mode = String(arg.dropFirst("-screenshotDiary=".count))
                    if mode == "record" || mode == "compose" {
                        showCaptureFlow = true
                    }
                }
                #endif
            }
        }
    }

    // MARK: 標題（蠟筆底線，同今天頁語彙）

    private var pageTitle: some View {
        HStack {
            Text("我的日記")
                .font(.doodleDisplay(26))
                .foregroundStyle(theme.ink)
                .scribbleUnderline()
            Spacer()
        }
        .padding(.top, 4)
    }

    // MARK: 空狀態

    private var emptyState: some View {
        VStack(spacing: 0) {
            pageTitle
                .padding(.horizontal)

            Spacer()

            MascotView(mood: .happy, size: 86)
                .rotationEffect(.degrees(-4))
            Text("今天發生了什麼有趣的事？")
                .font(.doodleDisplay(19))
                .foregroundStyle(theme.ink)
                .padding(.top, 14)
            Text("說給星寶聽，星寶幫你記下來")
                .font(.doodleBody(15))
                .foregroundStyle(theme.inkSoft)
                .padding(.top, 4)

            Spacer()

            // 大 CTA：同「記錄這個約定」的粗框按鈕語彙、微歪＋手繪麥克風
            Button {
                showCaptureFlow = true
            } label: {
                HStack(spacing: 10) {
                    DiaryMicIcon(size: 22)
                    Text("說今天的日記")
                }
            }
            .buttonStyle(.doodle(.primary))
            .rotationEffect(.degrees(0.8))
            .padding(.bottom, 48)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: 日記卡時間軸

    private var entryList: some View {
        ScrollView {
            VStack(spacing: 16) {
                pageTitle

                ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                    DiaryEntryCard(
                        entry: entry,
                        tilt: index.isMultiple(of: 2) ? -0.7 : 0.5,
                        isPlaying: playingEntryID == entry.id && player.isPlaying,
                        onTogglePlay: { togglePlay(entry) },
                        onTap: {
                            player.stop()
                            playingEntryID = nil
                            path.append(entry)
                        }
                    )
                }

                // FAB 的迴避空間
                Color.clear.frame(height: 76)
            }
            .padding(.horizontal)
        }
    }

    private func togglePlay(_ entry: DiaryEntry) {
        guard let data = entry.audioData else { return }
        if playingEntryID != entry.id {
            player.stop()
            playingEntryID = entry.id
        }
        player.togglePlay(data: data)
    }

    // MARK: FAB

    private var fabButton: some View {
        Button {
            showCaptureFlow = true
        } label: {
            DiaryMicIcon(size: 26)
                .frame(width: 60, height: 60)
                .background(Circle().fill(theme.primary))
                .overlay(Circle().stroke(theme.ink, lineWidth: 3))
                .background(Circle().fill(theme.ink).offset(x: 2, y: 3))
        }
        .buttonStyle(.plain)
        .rotationEffect(.degrees(1.5))
        .accessibilityLabel("說今天的日記")
    }
}

// MARK: - 日記卡（列表）

/// 一篇日記的時間軸卡：日期 DoodlePill＋心情星寶角標＋拍立得縮圖＋
/// 文字兩行＋播放 pill（顯時長）。整卡點按進詳情，播放 pill 原地播。
struct DiaryEntryCard: View {
    let entry: DiaryEntry
    var tilt: Double = 0
    var isPlaying: Bool = false
    var onTogglePlay: () -> Void = {}
    var onTap: () -> Void = {}

    @Environment(\.doodleTheme) private var theme

    var body: some View {
        DoodleCard(tilt: tilt) {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    DoodlePill(
                        label: DiaryEntryCard.dayLabel(for: entry.createdAt),
                        fill: theme.creamDeep
                    )
                    Spacer()
                    if let mood = entry.moodKind {
                        MascotView(mood: mood.mascotMood, size: 34, breathing: false)
                            .rotationEffect(.degrees(entry.id.uuidString.hashValue.isMultiple(of: 2) ? 6 : -5))
                            .accessibilityLabel(mood.displayName)
                    }
                }

                HStack(alignment: .top, spacing: 10) {
                    if let photo = entry.photo1Data, let image = UIImage(data: photo) {
                        DiaryPolaroid(image: image, width: 54, tilt: 2)
                    }
                    if entry.text.isEmpty {
                        Text("用聽的日記")
                            .font(.doodleBody(14))
                            .foregroundStyle(theme.inkSoft)
                            .italic()
                    } else {
                        Text(entry.text)
                            .font(.doodleBody(14))
                            .foregroundStyle(theme.ink)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    Spacer(minLength: 0)
                }

                if entry.audioData != nil {
                    Button(action: onTogglePlay) {
                        HStack(spacing: 5) {
                            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 10, weight: .bold))
                            Text(entry.audioDuration.diaryClockString)
                        }
                        .font(.doodleHandwrite(14))
                        .foregroundStyle(theme.ink)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(isPlaying ? theme.primary.opacity(0.45) : theme.cream))
                        .overlay(Capsule().stroke(theme.ink, lineWidth: 2))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isPlaying ? String(localized: "暫停") : String(localized: "播放我的聲音"))
                }
            }
            .padding(13)
        }
        .contentShape(Rectangle())
        .onTapGesture { onTap() }
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("看這篇日記")
    }

    /// 「7/31（週四）」式日期標籤 —— 用 localized template 讓 en/ja 自然重排。
    static func dayLabel(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = .current
        formatter.setLocalizedDateFormatFromTemplate("MdEEE")
        return formatter.string(from: date)
    }
}

// MARK: - 手繪麥克風 icon

/// diary-page.html 的手繪麥克風（膠囊 body＋弧形架＋短柄）翻成 Path，
/// FAB／空狀態 CTA 共用。線條 ink、膠囊 paper 填色 —— 與 tab 的手繪
/// 線條 icon 同一支筆。
struct DiaryMicIcon: View {
    var size: CGFloat = 24
    @Environment(\.doodleTheme) private var theme

    var body: some View {
        Canvas { ctx, canvasSize in
            let w = canvasSize.width
            let h = canvasSize.height
            let line = max(w * 0.085, 1.6)

            // 膠囊 body（paper 填色＋ink 邊）
            let bodyRect = CGRect(x: w * 0.335, y: h * 0.08, width: w * 0.33, height: h * 0.55)
            let capsule = Path(roundedRect: bodyRect, cornerRadius: bodyRect.width / 2)
            ctx.fill(capsule, with: .color(theme.paper))
            ctx.stroke(capsule, with: .color(theme.ink), style: StrokeStyle(lineWidth: line))

            // 弧形架
            var arc = Path()
            arc.move(to: CGPoint(x: w * 0.21, y: h * 0.46))
            arc.addQuadCurve(
                to: CGPoint(x: w * 0.79, y: h * 0.46),
                control: CGPoint(x: w * 0.5, y: h * 0.98)
            )
            ctx.stroke(arc, with: .color(theme.ink), style: StrokeStyle(lineWidth: line, lineCap: .round))

            // 短柄
            var stem = Path()
            stem.move(to: CGPoint(x: w * 0.5, y: h * 0.75))
            stem.addLine(to: CGPoint(x: w * 0.5, y: h * 0.92))
            ctx.stroke(stem, with: .color(theme.ink), style: StrokeStyle(lineWidth: line, lineCap: .round))
        }
        .frame(width: size, height: size)
    }
}

// MARK: - 拍立得照片

/// 白框＋膠帶＋微歪的拍立得貼紙（成長頁貼紙語彙延伸）。列表縮圖、
/// 編輯頁與詳情頁共用；`width` 控制整體尺寸，照片維持 4:3 裁切。
struct DiaryPolaroid: View {
    let image: UIImage
    var width: CGFloat = 66
    var tilt: Double = -2
    var showTape: Bool = true

    @Environment(\.doodleTheme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: width - 10, height: (width - 10) * 0.78)
                .clipped()
                .padding(.top, 5)
                .padding(.horizontal, 5)
            Color.clear.frame(width: width, height: width * 0.2)
        }
        .frame(width: width)
        .background(Rectangle().fill(.white))
        .overlay(Rectangle().stroke(theme.ink, lineWidth: 2))
        .background(Rectangle().fill(theme.ink.opacity(0.18)).offset(x: 2, y: 3))
        .overlay(alignment: .top) {
            if showTape {
                Rectangle()
                    .fill(theme.gold.opacity(0.75))
                    .frame(width: width * 0.62, height: width * 0.2)
                    .rotationEffect(.degrees(-3))
                    .offset(y: -width * 0.1)
            }
        }
        .rotationEffect(.degrees(tilt))
    }
}
