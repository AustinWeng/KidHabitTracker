import SwiftUI
import SwiftData
import PhotosUI

/// 1.15 旅行回憶：地點卡（PlaceCard artboard，.sheet、presentationDetents [.large]）。
/// 大回憶章（gold）＋地名＋行政區＋國旗＋「旅程名・yyyy.MM.dd」；「當時」年齡貼紙；
/// 「第一次」pill 列＋「＋ 加一個第一次」（alert 帶 TextField）；照片格 3 欄
/// （縮圖；＋格 PhotosPicker 單張加照片）；「一句話回憶」TextField；隱私 caption。
struct TravelPlaceCardView: View {
    let place: TravelPlace

    @Environment(\.modelContext) private var modelContext
    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.dismiss) private var dismiss
    @Query private var allProfiles: [UserProfile]

    @State private var quote: String
    @State private var showAddFirstAlert = false
    @State private var newFirstTag = ""
    @State private var pickerItem: PhotosPickerItem?
    @State private var isAddingPhoto = false
    @State private var addPhotoError: AddPhotoError?
    @State private var fullScreenPhoto: TravelPhoto?

    /// 「加照片」失敗原因（讀不到／存不進去）；alert 用。
    private enum AddPhotoError: Identifiable {
        case unreadable
        case saveFailed

        var id: Int { self == .unreadable ? 0 : 1 }

        var message: LocalizedStringKey {
            switch self {
            case .unreadable: return "讀不到這張照片，請確認已從 iCloud 下載後再試一次。"
            case .saveFailed: return "儲存資料時發生錯誤，請重試。"
            }
        }
    }

    /// 「第一次」標籤最長字數（超過會把 pill 列撐爆）。
    private static let maxFirstTagLength = 20

    init(place: TravelPlace) {
        self.place = place
        _quote = State(initialValue: place.quote)
    }

    private var photos: [TravelPhoto] { place.sortedPhotos }

    /// 這趟旅行的照片到軟上限了（TravelTrip.maxPhotosPerTrip）就收起「＋」格。
    private var isAtPhotoCap: Bool {
        (place.trip?.photoCount ?? 0) >= TravelTrip.maxPhotosPerTrip
    }

    private var ageLabels: [String] {
        guard let trip = place.trip else { return [] }
        return trip.participantProfiles(from: allProfiles).compactMap {
            TravelAgeLabel.text(name: $0.name, birthDate: $0.birthDate, at: place.visitedAt)
        }
    }

    var body: some View {
        ZStack {
            DoodlePaperBackground()
            ScrollView {
                VStack(alignment: .leading, spacing: 15) {
                    header
                    if !ageLabels.isEmpty {
                        section("當時") { ageStickers }
                    }
                    section("第一次") { firstTags }
                    section("照片") {
                        photoGrid
                        if isAtPhotoCap {
                            Text("這趟已經很豐富了！一趟最多 \(TravelTrip.maxPhotosPerTrip) 張照片。")
                                .parentFont(.doodleHandwrite(13))
                                .parentInkSoft()
                        }
                    }
                    section("一句話回憶") { quoteField }
                    Text("照片與地點只會存在這台裝置和你的 iCloud，不會上傳給我們。")
                        .parentFont(.doodleBody(12))
                        .parentInkSoft()
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 8)
                }
                .padding(.horizontal, 20)
                .padding(.top, 14)
                .padding(.bottom, 30)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .alert("加一個第一次", isPresented: $showAddFirstAlert) {
            TextField("例如：第一次搭飛機", text: $newFirstTag)
            Button("加入") { addFirstTag() }
            Button("取消", role: .cancel) { newFirstTag = "" }
        } message: {
            Text("記下孩子在這裡的第一次；不設數量、不設完成度。")
        }
        .alert("加不了這張照片", isPresented: Binding(
            get: { addPhotoError != nil },
            set: { if !$0 { addPhotoError = nil } }
        ), presenting: addPhotoError) { _ in
            Button("好", role: .cancel) {}
        } message: { error in
            Text(error.message)
        }
        .onChange(of: pickerItem) { _, item in
            if let item { addPhoto(item) }
        }
        // 一句話回憶：打字期間只動 @State，寫回 model＋bump updatedAt 留到
        // saveIfNeeded()（onSubmit／onDisappear 各一次）——否則每個字元都會
        // 觸發 autosave＋CloudKit 匯出，trip.updatedAt 也是迷你地圖快照 key。
        .onDisappear { saveIfNeeded() }
        .fullScreenCover(item: $fullScreenPhoto) { photo in
            TravelFullPhotoView(photo: photo)
        }
    }

    // MARK: ① 標題列

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            TravelStampView(
                name: place.name,
                dateText: TravelText.stampDate(place.visitedAt),
                size: 88,
                gold: true
            )
            .padding(.top, 4)
            .padding(.leading, 4)
            // 地名與日期由右側文字唸，章本身只報「回憶章」免得重複。
            .accessibilityLabel(String(localized: "回憶章"))
            VStack(alignment: .leading, spacing: 4) {
                Text(place.name)
                    .parentFont(.doodleTitle(20))
                    .parentInk()
                    .lineLimit(2)
                HStack(spacing: 4) {
                    Text(TravelText.regionLine(for: place))
                        .parentFont(.doodleBody(13))
                        .parentInkSoft()
                    if let flag = TravelFlag.emoji(countryCode: place.countryCode) {
                        Text(flag)
                            .font(.system(size: 14))
                            .accessibilityLabel(
                                Locale.current.localizedString(forRegionCode: place.countryCode) ?? place.countryCode
                            )
                    }
                }
                if let trip = place.trip {
                    Text("\(trip.title)・\(TravelText.stampDate(place.visitedAt))")
                        .parentFont(.doodleBody(12))
                        .parentInkSoft()
                        .lineLimit(1)
                }
            }
            .padding(.top, 8)
            Spacer(minLength: 0)
            // 內容區（非 toolbar）系統不補命中區：視覺 34pt、可點 44pt。
            DoodleNavCircleButton(systemName: "xmark", accessibility: String(localized: "關閉"), hitSize: 44) {
                dismiss()
            }
        }
    }

    // MARK: 區塊骨架

    private func section<Content: View>(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .parentFont(.doodleHandwrite(15))
                .parentInkSoft()
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: ② 當時

    /// 同旅程詳情摘要卡：可換行的 flow layout，孩子多或 en／ja 名字長時
    /// 落到下一行，不用橫向 ScrollView（會被卡片內緣切邊、沒有捲動提示）。
    private var ageStickers: some View {
        TravelFlowLayout(spacing: 14) {
            ForEach(Array(ageLabels.enumerated()), id: \.offset) { index, label in
                DoodleStickerChip(
                    text: label,
                    fill: theme.gold,
                    textColor: theme.ink,
                    tilt: index.isMultiple(of: 2) ? -1.2 : 1,
                    font: .doodleHandwrite(13)
                )
            }
        }
        .padding(.vertical, 2)
        .padding(.leading, 4)
    }

    // MARK: ③ 第一次

    private var firstTags: some View {
        TravelFlowLayout(spacing: 8) {
            ForEach(place.firstTagList, id: \.self) { tag in
                DoodlePill(label: tag, fill: theme.creamDeep)
                    // 打錯字可以拿掉：長按／VoiceOver 動作「移除」。
                    .contextMenu {
                        Button(role: .destructive) {
                            removeFirstTag(tag)
                        } label: {
                            Label("移除", systemImage: "trash")
                        }
                    }
                    .accessibilityAction(named: Text("移除")) { removeFirstTag(tag) }
            }
            Button {
                newFirstTag = ""
                showAddFirstAlert = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "plus")
                        .font(.system(size: 12, weight: .bold))
                    Text("加一個第一次")
                        .parentFont(.doodleHandwrite(14))
                }
                .parentInkSoft()
                .padding(.horizontal, 14)
                .frame(minHeight: 34)
                .background(
                    Capsule().stroke(
                        parentStyle == .classic ? Color.secondary.opacity(0.5) : theme.ink,
                        style: StrokeStyle(lineWidth: 2, dash: [5, 4])
                    )
                )
                // 視覺維持 34pt 與旁邊的 pill 對齊，命中區擴到 44pt（設計稿 .pill--dashed min-height:44）。
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("加一個第一次")
        }
    }

    // MARK: ④ 照片格

    private var photoGrid: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let inkSoft = theme.inkSoft
        let ink = theme.ink
        let paper = theme.paper
        let isClassic = parentStyle == .classic
        let photoCount = photos.count
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
            ForEach(Array(photos.enumerated()), id: \.element.id) { index, photo in
                Button {
                    fullScreenPhoto = photo
                } label: {
                    TravelPhotoThumbnail(photoID: photo.id, updatedAt: photo.updatedAt)
                        .aspectRatio(1, contentMode: .fit)
                        .clipShape(shape)
                        .overlay(shape.stroke(ink, lineWidth: isClassic ? 0 : 2.5))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "第 \(index + 1) 張照片，共 \(photoCount) 張"))
                .accessibilityHint(String(localized: "全螢幕檢視"))
            }
            if isAtPhotoCap {
                // 軟上限：不放「＋」格（正向口吻在下方 caption）。
                EmptyView()
            } else if isAddingPhoto {
                shape
                    .fill(paper)
                    .aspectRatio(1, contentMode: .fit)
                    .overlay(shape.stroke(inkSoft.opacity(0.6), style: StrokeStyle(lineWidth: 2.5, dash: [7, 6])))
                    .overlay(ProgressView().tint(ink))
                    .accessibilityLabel("星寶在整理照片…")
            } else {
                // iOS 27 SDK：PhotosPicker 的 label closure 是 Sendable，
                // 先把 theme 取成常數再進 closure。
                PhotosPicker(selection: $pickerItem, matching: .images, photoLibrary: .shared()) {
                    shape
                        .fill(paper)
                        .aspectRatio(1, contentMode: .fit)
                        .overlay(shape.stroke(ink, style: StrokeStyle(lineWidth: 2.5, dash: [7, 6])))
                        .overlay(
                            Image(systemName: "plus")
                                .font(.system(size: 24, weight: .bold))
                                .foregroundStyle(ink)
                        )
                }
                .accessibilityLabel("加照片")
            }
        }
    }

    // MARK: ⑤ 一句話回憶

    private var quoteField: some View {
        TextField("寫一句那天的回憶…", text: $quote)
            .parentFont(.doodleHandwrite(16))
            .parentInk()
            .doodleFieldBox()
            .submitLabel(.done)
            .onSubmit { saveIfNeeded() }
    }

    // MARK: Actions

    private func addFirstTag() {
        // 逗號是標籤分隔符，換成頓號；超長截到 maxFirstTagLength。
        let cleaned = newFirstTag
            .replacingOccurrences(of: ",", with: "、")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let tag = String(cleaned.prefix(Self.maxFirstTagLength))
        newFirstTag = ""
        guard !tag.isEmpty else { return }
        commitFirstTags(place.firstTagList + [tag])
    }

    private func removeFirstTag(_ tag: String) {
        commitFirstTags(place.firstTagList.filter { $0 != tag })
    }

    private func commitFirstTags(_ tags: [String]) {
        let before = place.firstTags
        place.setFirstTags(tags)
        guard place.firstTags != before else { return }
        place.updatedAt = Date()
        place.trip?.updatedAt = Date()
        do {
            try modelContext.save()
        } catch {
            modelContext.rollback()
        }
    }

    /// 一句話回憶：只在這裡寫回 model（trim 後真的變了才 bump updatedAt）。
    private func saveIfNeeded() {
        let trimmed = quote.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed != place.quote {
            place.quote = trimmed
            place.updatedAt = Date()
            place.trip?.updatedAt = Date()
        }
        guard modelContext.hasChanges else { return }
        do {
            try modelContext.save()
        } catch {
            modelContext.rollback()
        }
    }

    /// 單張加照片：loadTransferable → TravelPhotoMetadata（只記 takenAt）→
    /// DiaryPhotoCompressor（背景）→ TravelPhoto 插進這個地點。
    /// 讀不到（iCloud 未下載／離線）或存不進去都會跳 alert，不再靜默吞掉。
    private func addPhoto(_ item: PhotosPickerItem) {
        isAddingPhoto = true
        Task {
            defer {
                isAddingPhoto = false
                pickerItem = nil
            }
            guard let raw = try? await item.loadTransferable(type: Data.self), !raw.isEmpty else {
                addPhotoError = .unreadable
                return
            }
            // EXIF 要在壓縮前讀（壓縮會剝掉）；純 CPU，丟背景。
            let metadata = await Task.detached(priority: .userInitiated) {
                TravelPhotoMetadata.extract(from: raw)
            }.value
            guard let compressed = await DiaryPhotoCompressor.compressInBackground(raw) else {
                addPhotoError = .unreadable
                return
            }
            let photo = TravelPhoto(
                place: place,
                imageData: compressed,
                takenAt: metadata?.takenAtLocal,
                sortOrder: place.photos?.count ?? 0
            )
            modelContext.insert(photo)
            place.updatedAt = Date()
            if let trip = place.trip {
                trip.updatedAt = Date()
                if trip.coverPhotoId == nil { trip.coverPhotoId = photo.id }
            }
            do {
                try modelContext.save()
            } catch {
                modelContext.rollback()
                addPhotoError = .saveFailed
            }
        }
    }
}

// MARK: - 全螢幕看圖（唯一會讀原檔的地方）

private struct TravelFullPhotoView: View {
    let photo: TravelPhoto

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                ProgressView()
                    .tint(.white)
            }
        }
        .overlay(alignment: .topTrailing) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(20)
            }
            .accessibilityLabel("關閉")
        }
        .onTapGesture { dismiss() }
        .task {
            image = await TravelThumbnailLoader.loadFullImage(
                photoID: photo.id, container: modelContext.container
            )
        }
    }
}

// MARK: - 簡易換行排版（「第一次」pill 列、「當時」年齡貼紙列）

/// 由左到右排、放不下就換行的最小 Layout（iOS 16+），給短 pill／貼紙列用（地點卡、旅程詳情共用）。
struct TravelFlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            usedWidth = max(usedWidth, x - spacing)
        }
        let width = maxWidth == .infinity ? usedWidth : maxWidth
        return CGSize(width: width, height: y + rowHeight)
    }

    /// 先分行再放：同一行內垂直置中（44pt 的「＋ 加一個第一次」與 34pt 的 pill 對齊）。
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var rows: [[(index: Int, size: CGSize)]] = [[]]
        var x: CGFloat = 0
        for (index, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > bounds.width {
                rows.append([])
                x = 0
            }
            rows[rows.count - 1].append((index, size))
            x += size.width + spacing
        }
        var y = bounds.minY
        for row in rows {
            let rowHeight = row.map(\.size.height).max() ?? 0
            var rowX = bounds.minX
            for item in row {
                let offsetY = (rowHeight - item.size.height) / 2
                subviews[item.index].place(at: CGPoint(x: rowX, y: y + offsetY), proposal: .unspecified)
                rowX += item.size.width + spacing
            }
            y += rowHeight + spacing
        }
    }
}
