import SwiftUI
import SwiftData
import ImageIO

// MARK: - 1.11 語音日記：日記 tab（列表／空狀態）
//
// 設計正本：diary-page.html（「日記 tab・空狀態」與「日記 tab・日記本」
// 兩個 stage）。視覺鐵則：全走 Doodle 語彙 —— DoodleCard 交錯微歪、
// DoodlePill 日期、蠟筆底線標題、心情星寶角標、拍立得縮圖、
// FAB/CTA＝palette 主色手繪麥克風。

struct DiaryListView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.doodleTheme) private var theme
    /// 1.17 第 5 批：B／C 拿掉墨框、硬陰影與旋轉（§3、§5.2）；手繪塗鴉與
    /// `.classic` 分支是 1.16 手繪 A 原樣。
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens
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
        // 1.17.4（P1-1）：不看孤兒列、同 id 多列取優先那一列。
        return allProfiles.liveRow(id: id)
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
            .task {
                // 1.13：清掉已刪日記留下的縮圖快取（背景、只列目錄）。
                let keys = Set(allEntries.map { DiaryThumbnailCache.key(id: $0.id, updatedAt: $0.updatedAt) })
                Task.detached(priority: .utility) {
                    DiaryThumbnailCache.prune(keepingKeys: keys)
                }
            }
        }
    }

    // MARK: 標題（蠟筆底線，同今天頁語彙）

    private var isStyled: Bool { !visualStyle.isLegacyLook }

    private var pageTitle: some View {
        HStack {
            if isStyled {
                // §2.5 頁面大標 h1（同「我的」「獎勵商店」）：B 黃塗痕、C 螢光筆塊。
                Text("我的日記")
                    .font(.styleDisplay(26))
                    .foregroundStyle(tokens.ink)
                    .highlighterMark()
            } else {
                Text("我的日記")
                    .font(.doodleDisplay(26))
                    .foregroundStyle(theme.ink)
                    .scribbleUnderline()
            }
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

            // §2.3：B 的星寶只留 −6°～−8° 的小角度，C 完全不轉。
            MascotView(mood: .happy, size: 86)
                .rotationEffect(.degrees(isStyled ? (visualStyle == .candy ? -8 : 0) : -4))
            Text("今天發生了什麼有趣的事？")
                .font(isStyled ? .styleTitle(visualStyle == .candy ? 19 : 18) : .doodleDisplay(19))
                .foregroundStyle(isStyled ? tokens.ink : theme.ink)
                .padding(.top, 14)
            Text("說給星寶聽，星寶幫你記下來")
                .font(isStyled ? .styleBody(visualStyle == .candy ? 15 : 14) : .doodleBody(15))
                .foregroundStyle(isStyled ? tokens.inkSoft : theme.inkSoft)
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
            .rotationEffect(.degrees(isStyled ? 0 : 0.8))
            .padding(.bottom, 48)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: 日記卡時間軸

    private var entryList: some View {
        ScrollView {
            // 1.13：LazyVStack——只建構看得到的卡（舊版 VStack 一進分頁就
            // 把全部日記的縮圖一起解碼）。
            LazyVStack(spacing: 16) {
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

    @ViewBuilder
    private var fabButton: some View {
        if isStyled {
            // B：主題糖果色圓＋4pt 白邊＋帶色柔影；C：白圓＋2.5pt 按鈕色框（同完成鈕）。
            Button {
                showCaptureFlow = true
            } label: {
                StyleCircleFace(kind: .prominent, diameter: 60) {
                    DiaryMicIcon(size: 26)
                }
            }
            .buttonStyle(StylePressScaleButtonStyle())
            .accessibilityLabel("說今天的日記")
        } else {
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
}

// MARK: - 日記卡（列表）

/// 一篇日記的時間軸卡：日期 DoodlePill＋心情星寶角標＋拍立得縮圖＋
/// 文字兩行＋播放 pill（顯時長）。整卡點按進詳情，播放 pill 原地播。
///
/// 1.13 記憶體：卡片**不碰** entry 的 externalStorage 欄位（audioData／
/// photo1Data——一經存取整份 blob 就常駐在 model 物件上）。縮圖走
/// DiaryThumbnailCache（背景 context 讀一次、縮成 200px 存 Caches），
/// 有無原聲用 audioDuration 判斷，音檔只在點播放時才讀。
struct DiaryEntryCard: View {
    let entry: DiaryEntry
    var tilt: Double = 0
    var isPlaying: Bool = false
    var onTogglePlay: () -> Void = {}
    var onTap: () -> Void = {}

    @Environment(\.doodleTheme) private var theme
    @Environment(\.modelContext) private var modelContext
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens
    /// 拍立得縮圖（快取命中或背景產生後才有）。
    @State private var thumbnail: UIImage?

    private var isStyled: Bool { !visualStyle.isLegacyLook }

    private var thumbnailKey: String {
        DiaryThumbnailCache.key(id: entry.id, updatedAt: entry.updatedAt)
    }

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
                            .rotationEffect(.degrees(mascotTilt))
                            .accessibilityLabel(mood.displayName)
                    }
                }

                HStack(alignment: .top, spacing: 10) {
                    if let thumbnail {
                        DiaryPolaroid(image: thumbnail, width: 54, tilt: 2)
                    }
                    if entry.text.isEmpty {
                        if isStyled {
                            Text("用聽的日記")
                                .font(.styleBody(14))
                                .foregroundStyle(tokens.inkSoft)
                        } else {
                            Text("用聽的日記")
                                .font(.doodleBody(14))
                                .foregroundStyle(theme.inkSoft)
                                .italic()
                        }
                    } else {
                        Text(entry.text)
                            .font(isStyled ? .styleBody(14) : .doodleBody(14))
                            .foregroundStyle(isStyled ? tokens.ink : theme.ink)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    Spacer(minLength: 0)
                }

                if entry.audioDuration > 0 {
                    Button(action: onTogglePlay) {
                        if isStyled {
                            DiaryPlayPillFace(
                                isPlaying: isPlaying,
                                duration: entry.audioDuration.diaryClockString
                            )
                        } else {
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
        .task(id: thumbnailKey) { await loadThumbnail() }
    }

    /// 心情星寶的角度：1.16 依日記 id 左右交錯；B 固定 −6°（§2.3 星寶的小角度），C 不轉。
    private var mascotTilt: Double {
        switch visualStyle {
        case .candy:     return -6
        case .storybook: return 0
        case .classic, .doodle: return entry.id.uuidString.hashValue.isMultiple(of: 2) ? 6 : -5
        }
    }

    /// 縮圖：記憶體快取 → 磁碟快取 → 背景 context 讀 photo1Data 縮圖並落快取。
    /// 主 context 的 entry 物件從頭到尾不碰 blob。
    private func loadThumbnail() async {
        let key = thumbnailKey
        if DiaryThumbnailCache.isKnownInMemory(key) {
            thumbnail = DiaryThumbnailCache.cachedInMemory(key)   // nil＝這篇沒照片
            return
        }
        let container = modelContext.container
        let entryID = entry.id
        let loaded = await Task.detached(priority: .utility) { () -> UIImage? in
            if let cached = DiaryThumbnailCache.cachedOnDisk(key) {
                return cached
            }
            return DiaryThumbnailCache.generate(entryID: entryID, key: key, container: container)
        }.value
        guard !Task.isCancelled else { return }
        thumbnail = loaded
    }

    /// 「7/31（週四）」式日期標籤 —— 用 localized template 讓 en/ja 自然重排。
    static func dayLabel(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = .current
        formatter.setLocalizedDateFormatFromTemplate("MdEEE")
        return formatter.string(from: date)
    }
}

// MARK: - 列表縮圖快取（1.13）

/// 日記卡的拍立得縮圖快取。
///
/// 為什麼要有：DiaryEntry 的照片是 `.externalStorage` blob，**只要碰一下
/// 屬性（連判 nil 都算）整份就載進來並常駐在 model 物件上**——舊版列表
/// 每張卡直接讀 photo1Data 解碼，100 篇≈300–400 MB 常駐。這裡改成：
///   1. 第一次看到某篇 → 背景開一個**臨時 ModelContext** 讀 photo1Data、
///      用 ImageIO 縮成 ≤200px JPEG 存進 Caches/DiaryThumbnails/，context
///      隨即釋放（主 context 的物件永遠不碰 blob）；
///   2. 之後只讀小檔（≈10 KB）＋記憶體 NSCache；
///   3. 沒照片也寫一個標記檔，下次不用再開 blob 就知道。
/// 快取 key 帶 updatedAt，日記改過就重做；`prune` 掃掉已刪日記的檔案。
/// Caches 目錄系統空間吃緊時可能被清——重新產生即可，不是資料正本。
enum DiaryThumbnailCache {
    /// 縮圖最長邊（px）。卡片 54pt 拍立得 @3x ≈ 132px，200 留餘裕。
    static let maxPixelSize = 200
    private static let noPhotoExtension = "nophoto"
    private static let imageExtension = "jpg"

    /// 記憶體層：UIImage 或 NSNull（＝這篇沒照片）。NSCache 本身執行緒安全。
    nonisolated(unsafe) private static let memory = NSCache<NSString, AnyObject>()

    static var directory: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return caches.appendingPathComponent("DiaryThumbnails", isDirectory: true)
    }

    static func key(id: UUID, updatedAt: Date) -> String {
        "\(id.uuidString)-\(Int(updatedAt.timeIntervalSince1970))"
    }

    /// 記憶體快取命中的縮圖；nil = 沒查過**或**這篇沒照片（兩者對 UI 都是不顯示）。
    static func cachedInMemory(_ key: String) -> UIImage? {
        memory.object(forKey: key as NSString) as? UIImage
    }

    /// 記憶體是否已記錄這個 key（含「沒照片」）。
    static func isKnownInMemory(_ key: String) -> Bool {
        memory.object(forKey: key as NSString) != nil
    }

    /// 磁碟快取：小檔或「沒照片」標記。命中就順手放進記憶體層。
    /// 回傳 nil = 磁碟沒有紀錄（要去產生）；`.some(nil)` = 記錄為沒照片。
    static func cachedOnDisk(_ key: String) -> UIImage?? {
        let imageURL = directory.appendingPathComponent(key).appendingPathExtension(imageExtension)
        if let data = try? Data(contentsOf: imageURL), let image = UIImage(data: data) {
            memory.setObject(image, forKey: key as NSString)
            return .some(image)
        }
        let markerURL = directory.appendingPathComponent(key).appendingPathExtension(noPhotoExtension)
        if FileManager.default.fileExists(atPath: markerURL.path) {
            memory.setObject(NSNull(), forKey: key as NSString)
            return .some(nil)
        }
        return nil
    }

    /// 背景產生：臨時 context 讀 photo1Data → 縮圖 → 落快取。
    /// 回傳縮圖（沒照片回 nil，並寫標記）。
    static func generate(entryID: UUID, key: String, container: ModelContainer) -> UIImage? {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        var descriptor = FetchDescriptor<DiaryEntry>(predicate: #Predicate { $0.id == entryID })
        descriptor.fetchLimit = 1
        let photoData = (try? context.fetch(descriptor).first)?.photo1Data
        let thumbnailData = photoData.flatMap { makeThumbnailData(from: $0, maxPixelSize: maxPixelSize) }
        let image = thumbnailData.flatMap { UIImage(data: $0) }
        store(thumbnailData: image == nil ? nil : thumbnailData, image: image, key: key)
        return image
    }

    /// ImageIO 縮圖（不先解整張大圖；套 EXIF 方向）。純函數，單元測試直測。
    static func makeThumbnailData(from data: Data, maxPixelSize: Int) -> Data? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: cgImage).jpegData(compressionQuality: 0.8)
    }

    private static func store(thumbnailData: Data?, image: UIImage?, key: String) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let thumbnailData, let image {
            memory.setObject(image, forKey: key as NSString)
            try? thumbnailData.write(
                to: directory.appendingPathComponent(key).appendingPathExtension(imageExtension),
                options: .atomic
            )
        } else {
            memory.setObject(NSNull(), forKey: key as NSString)
            FileManager.default.createFile(
                atPath: directory.appendingPathComponent(key).appendingPathExtension(noPhotoExtension).path,
                contents: nil
            )
        }
    }

    /// 掃掉不在 `keepingKeys` 裡的快取檔（日記已刪／已改）。回傳刪掉的檔數。
    @discardableResult
    static func prune(keepingKeys: Set<String>) -> Int {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else {
            return 0
        }
        var removed = 0
        for name in names {
            let key = (name as NSString).deletingPathExtension
            guard !keepingKeys.contains(key) else { continue }
            if (try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))) != nil {
                removed += 1
            }
        }
        return removed
    }

    /// 測試用：清空整個快取（記憶體＋磁碟）。
    static func removeAll() {
        memory.removeAllObjects()
        try? FileManager.default.removeItem(at: directory)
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
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    var body: some View {
        if visualStyle.isLegacyLook {
            legacyBody
        } else {
            styledBody
        }
    }

    /// 1.17 B／C：白框拍立得、不旋轉、不貼膠帶（膠帶與歪斜是手繪 A 的剪貼簿語彙）。
    /// B＝藍色柔影（§2.3 白卡）；C＝1.5pt `#ECE6DC` 細邊＋中性柔影。沒有墨框與硬陰影。
    private var styledBody: some View {
        let candy = visualStyle == .candy
        let shape = RoundedRectangle(cornerRadius: max(4, width * 0.07), style: .continuous)
        let inner = RoundedRectangle(cornerRadius: max(2, width * 0.035), style: .continuous)
        return VStack(spacing: 0) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: width - 10, height: (width - 10) * 0.78)
                .clipShape(inner)
                .padding(.top, 5)
                .padding(.horizontal, 5)
            Color.clear.frame(width: width, height: width * 0.2)
        }
        .frame(width: width)
        .background(
            shape
                .fill(tokens.surface)
                .shadow(
                    color: tokens.cardShadowColor,
                    radius: min(candy ? 9 : 8, width * 0.12),
                    x: 0,
                    y: min(candy ? 8 : 6, width * 0.1)
                )
        )
        .overlay(shape.strokeBorder(candy ? Color.clear : tokens.cardBorder, lineWidth: 1.5))
    }

    /// 1.16 原樣。
    private var legacyBody: some View {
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
