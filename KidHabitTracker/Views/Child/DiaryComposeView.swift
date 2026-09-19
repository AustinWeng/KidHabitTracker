import SwiftUI
import SwiftData
import PhotosUI
import ImageIO

// MARK: - 1.11 語音日記：說完了・貼照片選心情
//
// 設計正本：diary-page.html「說完了・貼照片選心情」stage。
// 文字卡（可捲讀、可編輯但不強迫）＋播放 pill＋「再說一次」；
// 拍立得照片 ×3（PhotosPicker，**不加 PIN** —— 日記照片只存本機＋
// 自己的 iCloud 私有庫）；星寶心情 5 選 1 可跳過；
// CTA「收進日記本」＝ink 深底黃字（darkInk）、微歪 → 存檔＋小星星動畫。

struct DiaryComposeView: View {
    let child: UserProfile?
    let result: DiaryRecordingResult
    var screenshotDemo: Bool = false
    /// 「再說一次」（已確認）：呼叫端回錄音頁。
    let onRetake: () -> Void
    /// 存檔完成（或 demo 關閉）：呼叫端 dismiss 整個 flow。
    let onDone: () -> Void

    @Environment(\.doodleTheme) private var theme
    @Environment(\.modelContext) private var modelContext

    @State private var text: String = ""
    @State private var selectedMood: DiaryMood?
    @State private var photoDatas: [Data] = []
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var confirmRetake = false
    @State private var saveError = false
    /// 存檔小星星動畫進行中（收尾後才 onDone）。
    @State private var savedBurst = false
    /// 1.13：選好的照片正在背景縮圖／壓縮（顯示處理中、暫停收進日記本）。
    @State private var isProcessingPhotos = false

    /// 照片壓縮口徑（spec 表）：JPEG 0.7、長邊 1600px（實作見 DiaryPhotoCompressor）。
    static let photoMaxDimension: CGFloat = DiaryPhotoCompressor.maxDimension
    static let photoJPEGQuality: CGFloat = DiaryPhotoCompressor.jpegQuality

    var body: some View {
        ZStack {
            // 淺底格線紙（同日記 tab 的紙感）
            theme.bgBase.ignoresSafeArea()
            RuledPaperBackground(spacing: 26)
                .ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    // 標題＋蠟筆底線
                    Text("今天的日記")
                        .font(.doodleDisplay(24))
                        .foregroundStyle(theme.ink)
                        .scribbleUnderline()
                        .padding(.top, 18)

                    textCard

                    Text("貼上照片")
                        .font(.doodleHandwrite(17))
                        .foregroundStyle(theme.ink)
                        .padding(.top, 2)
                    photoRow

                    Text("今天的心情")
                        .font(.doodleHandwrite(17))
                        .foregroundStyle(theme.ink)
                        .padding(.top, 2)
                    moodRow

                    saveButton
                        .padding(.top, 14)
                        .padding(.bottom, 30)
                }
                .padding(.horizontal, 20)
            }

            if savedBurst {
                DiarySaveBurst()
                    .allowsHitTesting(false)
            }
        }
        .onAppear {
            text = result.text
            #if DEBUG
            if screenshotDemo {
                selectedMood = .happy
                if photoDatas.isEmpty, let demo = DiaryComposeView.demoGradientPhotoData() {
                    photoDatas = [demo]
                }
            }
            #endif
        }
        .confirmationDialog("再說一次嗎？", isPresented: $confirmRetake, titleVisibility: .visible) {
            Button("重新說", role: .destructive) { onRetake() }
            Button("不用，繼續寫", role: .cancel) {}
        } message: {
            Text("剛剛錄的聲音和文字會換成新的喔。")
        }
        .alert("儲存失敗", isPresented: $saveError) {
            Button("好", role: .cancel) {}
        } message: {
            Text("儲存資料時發生錯誤，請重試。")
        }
        .onChange(of: pickerItems) { _, newItems in
            loadPickedPhotos(newItems)
        }
    }

    // MARK: 文字卡（可捲讀、可編輯）＋播放／再說一次

    private var textCard: some View {
        DoodleCard(tilt: -0.7) {
            VStack(alignment: .leading, spacing: 10) {
                if text.isEmpty && !result.text.isEmpty {
                    // 不會發生：text 以 result.text 初始化。保留給型別推導。
                    EmptyView()
                }
                TextEditor(text: $text)
                    .font(.doodleBody(16))
                    .foregroundStyle(theme.ink)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 96, maxHeight: 170)
                    .overlay(alignment: .topLeading) {
                        if text.isEmpty {
                            Text("沒有字也沒關係，聲音都幫你留著")
                                .font(.doodleBody(15))
                                .foregroundStyle(theme.inkSoft.opacity(0.7))
                                .padding(.top, 8)
                                .padding(.leading, 5)
                                .allowsHitTesting(false)
                        }
                    }

                HStack(spacing: 8) {
                    DiaryPlaybackPill(
                        audioData: result.audioData.isEmpty ? nil : result.audioData,
                        duration: result.duration,
                        label: String(localized: "我的聲音")
                    )
                    Button {
                        confirmRetake = true
                    } label: {
                        Text("再說一次")
                            .font(.doodleHandwrite(14))
                            .foregroundStyle(theme.ink)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(theme.secondary.opacity(0.45)))
                            .overlay(Capsule().stroke(theme.ink, lineWidth: 2))
                    }
                    .buttonStyle(.plain)
                    Spacer()
                }
            }
            .padding(13)
        }
    }

    // MARK: 拍立得照片列（×3、不加 PIN）

    private var photoRow: some View {
        HStack(alignment: .top, spacing: 14) {
            ForEach(Array(photoDatas.enumerated()), id: \.offset) { index, data in
                if let image = UIImage(data: data) {
                    DiaryPolaroid(image: image, width: 72, tilt: index.isMultiple(of: 2) ? -2 : 2)
                        .overlay(alignment: .topTrailing) {
                            Button {
                                photoDatas.remove(at: index)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 10, weight: .heavy))
                                    .foregroundStyle(theme.ink)
                                    .frame(width: 22, height: 22)
                                    .background(Circle().fill(theme.paper))
                                    .overlay(Circle().stroke(theme.ink, lineWidth: 2))
                            }
                            .buttonStyle(.plain)
                            .offset(x: 8, y: -8)
                            .accessibilityLabel("拿掉這張照片")
                        }
                }
            }

            if isProcessingPhotos {
                // 1.13：背景縮圖中——同尺寸的處理中格，取代「＋」
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(theme.inkSoft.opacity(0.6), style: StrokeStyle(lineWidth: 2.5, dash: [7, 6]))
                    .frame(width: 68, height: 68)
                    .overlay(
                        ProgressView()
                            .tint(theme.ink)
                    )
                    .accessibilityLabel("星寶在整理照片…")
            } else if photoDatas.count < 3 {
                // iOS 27 SDK：PhotosPicker 的 label closure 是 Sendable，不能在
                // 裡面讀 MainActor 的 @Environment theme——先取值再進 closure。
                let inkSoft = theme.inkSoft
                PhotosPicker(
                    selection: $pickerItems,
                    maxSelectionCount: 3 - photoDatas.count,
                    matching: .images,
                    photoLibrary: .shared()
                ) {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(inkSoft.opacity(0.6), style: StrokeStyle(lineWidth: 2.5, dash: [7, 6]))
                        .frame(width: 68, height: 68)
                        .overlay(
                            Image(systemName: "plus")
                                .font(.system(size: 22, weight: .bold))
                                .foregroundStyle(inkSoft.opacity(0.7))
                        )
                }
                .accessibilityLabel("貼上照片")
            }
            Spacer()
        }
        .padding(.top, 6)
    }

    /// 1.13：解碼＋縮圖＋JPEG 編碼全部在背景（DiaryPhotoCompressor 走
    /// Task.detached）。舊版 `Task {}` 在 View 內建立、繼承 MainActor，
    /// 每張 12MP 照片卡 UI 數百毫秒；處理中顯示轉圈並暫停「收進日記本」。
    private func loadPickedPhotos(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        isProcessingPhotos = true
        let slots = max(3 - photoDatas.count, 0)
        Task {
            var newDatas: [Data] = []
            for item in items.prefix(slots) {
                // loadTransferable 本身是 async（Photos 在自己的 queue 讀檔），
                // 拿到 raw Data 後才丟背景壓縮。
                guard let raw = try? await item.loadTransferable(type: Data.self) else { continue }
                if let compressed = await DiaryPhotoCompressor.compressInBackground(raw) {
                    newDatas.append(compressed)
                }
            }
            photoDatas = Array((photoDatas + newDatas).prefix(3))
            pickerItems = []
            isProcessingPhotos = false
        }
    }

    // 1.13：compressedPhotoData 移到 DiaryPhotoCompressor（檔尾）。1.12.2 的
    // 「scale 固定 1」修法（UIGraphicsImageRenderer 預設吃螢幕 scale、@3x 做出
    // 4800×3600）由 ImageIO 版本天然涵蓋——kCGImageSourceThumbnailMaxPixelSize
    // 以像素計，DiaryPhotoProcessingTests 鎖住 1600px 口徑。

    // MARK: 心情 5 選 1（可跳過）

    private var moodRow: some View {
        HStack(spacing: 10) {
            ForEach(DiaryMood.allCases, id: \.self) { mood in
                let selected = selectedMood == mood
                Button {
                    // 再點一下取消（可跳過的心情本來就允許不選）
                    selectedMood = selected ? nil : mood
                } label: {
                    MascotView(mood: mood.mascotMood, size: selected ? 44 : 40, breathing: false)
                        .padding(4)
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(selected ? theme.cream : .clear)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(selected ? theme.ink : .clear, lineWidth: 3)
                        )
                        .rotationEffect(.degrees(selected ? -2 : 0))
                        .opacity(selected || selectedMood == nil ? 1 : 0.4)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(mood.displayName)
                .accessibilityAddTraits(selected ? [.isSelected] : [])
            }
            Spacer()
        }
        .padding(.top, 4)
    }

    // MARK: 收進日記本

    private var saveButton: some View {
        Button {
            save()
        } label: {
            Text("收進日記本")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.doodle(.darkInk, fullWidth: true))
        .rotationEffect(.degrees(0.6))
        // 照片還在背景整理時先不收——否則這篇會少掉正在處理的照片。
        .disabled(savedBurst || isProcessingPhotos)
        .opacity(isProcessingPhotos ? 0.6 : 1)
    }

    private func save() {
        #if DEBUG
        if screenshotDemo {
            // 截圖模式不写库：只走動畫收尾
            triggerBurstThenDone()
            return
        }
        #endif
        let entry = DiaryEntry(
            child: child,
            text: text.trimmingCharacters(in: .whitespacesAndNewlines),
            mood: selectedMood,
            audioData: result.audioData.isEmpty ? nil : result.audioData,
            audioDuration: result.duration
        )
        entry.photos = photoDatas
        modelContext.insert(entry)
        do {
            try modelContext.save()
        } catch {
            modelContext.delete(entry)
            saveError = true
            return
        }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        triggerBurstThenDone()
    }

    /// 存檔小星星動畫（輕量 scale+opacity 星星散開），收尾後 dismiss。
    private func triggerBurstThenDone() {
        if UIAccessibility.isReduceMotionEnabled {
            onDone()
            return
        }
        withAnimation(.easeOut(duration: 0.2)) { savedBurst = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.85) {
            onDone()
        }
    }

    #if DEBUG
    /// -screenshotDiary=compose 的漸層 demo 照片（程式畫，不放大檔）。
    nonisolated static func demoGradientPhotoData() -> Data? {
        let size = CGSize(width: 480, height: 360)
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { ctx in
            let colors = [
                UIColor(red: 1.0, green: 0.84, blue: 0.31, alpha: 0.5).cgColor,
                UIColor(red: 0.96, green: 0.56, blue: 0.69, alpha: 0.5).cgColor,
                UIColor(red: 0.47, green: 0.53, blue: 0.80, alpha: 0.4).cgColor,
            ]
            guard let gradient = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: colors as CFArray, locations: [0, 0.5, 1]
            ) else { return }
            ctx.cgContext.drawLinearGradient(
                gradient,
                start: .zero,
                end: CGPoint(x: size.width, y: size.height),
                options: []
            )
        }
        return image.jpegData(compressionQuality: 0.7)
    }
    #endif
}

// MARK: - 照片壓縮（1.13：獨立於 View，才能真的在背景跑）

/// 日記照片的入庫口徑：長邊 1600 **px**、JPEG 0.7。
///
/// 放在 View 外面的原因：Swift 6 下 `View` 是 @MainActor，struct 裡的
/// static func 全部繼承 MainActor isolation——從 Task.detached 呼叫只會
/// 被 hop 回主執行緒，等於沒搬。
/// 實作走 ImageIO 的 downsample（CGImageSourceCreateThumbnailAtIndex）：
/// 不先把 12MP 原圖整張解碼再重繪，記憶體與時間都只剩零頭；
/// 尺寸以像素計、跟螢幕 scale 無關（舊版 UIGraphicsImageRenderer 預設
/// 用螢幕 scale，@3x 機型會做出 4800×3600 的「1600pt」圖）；
/// `CreateThumbnailWithTransform` 把 EXIF 方向套進像素，和舊版 draw(in:) 一致。
enum DiaryPhotoCompressor {
    static let maxDimension: CGFloat = 1600
    static let jpegQuality: CGFloat = 0.7

    /// 在背景執行緒壓縮（Task.detached）。
    static func compressInBackground(_ raw: Data) async -> Data? {
        await Task.detached(priority: .userInitiated) {
            compressedPhotoData(from: raw)
        }.value
    }

    /// 同步版（純函數，單元測試直測）：長邊 ≤ 1600px、JPEG 0.7。
    static func compressedPhotoData(from raw: Data, maxDimension: CGFloat = maxDimension) -> Data? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(raw as CFData, sourceOptions) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(maxDimension),
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: cgImage).jpegData(compressionQuality: jpegQuality)
    }
}

// MARK: - 播放 pill（compose／詳情共用）

/// 「▶ N:NN 我的聲音」pill：點播／點停，播放中換 pause 圖示。
struct DiaryPlaybackPill: View {
    let audioData: Data?
    let duration: TimeInterval
    var label: String? = nil

    @Environment(\.doodleTheme) private var theme
    @State private var player = DiaryAudioPlayer()

    var body: some View {
        Button {
            if let audioData { player.togglePlay(data: audioData) }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 10, weight: .bold))
                Text(duration.diaryClockString)
                if let label {
                    Text(label)
                }
            }
            .font(.doodleHandwrite(14))
            .foregroundStyle(theme.ink)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(Capsule().fill(player.isPlaying ? theme.primary.opacity(0.45) : theme.cream))
            .overlay(Capsule().stroke(theme.ink, lineWidth: 2))
        }
        .buttonStyle(.plain)
        .disabled(audioData == nil)
        .onDisappear { player.stop() }
        // 1.11 修復批：播放失敗不再靜默——溫和錯誤卡（三入口一致）。
        .diaryPlaybackErrorPresenter(player)
        .accessibilityLabel(player.isPlaying ? String(localized: "暫停") : String(localized: "播放我的聲音"))
    }
}

// MARK: - 存檔小星星動畫

/// 「收進日記本」的輕量慶祝：6 顆小星星從中心散開淡出（scale+opacity，
/// 一次性、0.8 秒內結束 —— 刻意不用全螢幕煙火）。
struct DiarySaveBurst: View {
    @Environment(\.doodleTheme) private var theme
    @State private var animate = false

    private static let directions: [(dx: CGFloat, dy: CGFloat, size: CGFloat)] = [
        (-70, -80, 16), (60, -95, 20), (-95, -10, 14),
        (95, -25, 17), (-45, 60, 15), (55, 50, 13),
    ]

    var body: some View {
        ZStack {
            ForEach(0..<Self.directions.count, id: \.self) { i in
                let d = Self.directions[i]
                StarShape(points: 5, innerRatio: 0.45)
                    .fill(theme.starIcon)
                    .overlay(
                        StarShape(points: 5, innerRatio: 0.45)
                            .stroke(theme.ink, style: StrokeStyle(lineWidth: 1.6, lineJoin: .round))
                    )
                    .frame(width: d.size, height: d.size)
                    .offset(x: animate ? d.dx : 0, y: animate ? d.dy : 0)
                    .scaleEffect(animate ? 1 : 0.3)
                    .opacity(animate ? 0 : 1)
            }
        }
        .onAppear {
            withAnimation(.easeOut(duration: 0.8)) { animate = true }
        }
    }
}
