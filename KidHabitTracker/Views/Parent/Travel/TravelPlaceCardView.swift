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
    @State private var fullScreenPhoto: TravelPhoto?

    init(place: TravelPlace) {
        self.place = place
        _quote = State(initialValue: place.quote)
    }

    private var photos: [TravelPhoto] { place.sortedPhotos }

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
                    section("照片") { photoGrid }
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
        .onChange(of: pickerItem) { _, item in
            if let item { addPhoto(item) }
        }
        .onChange(of: quote) { _, newValue in
            updateQuote(newValue)
        }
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
            DoodleNavCircleButton(systemName: "xmark", accessibility: String(localized: "關閉")) {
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

    private var ageStickers: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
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
    }

    // MARK: ③ 第一次

    private var firstTags: some View {
        TravelFlowLayout(spacing: 8) {
            ForEach(place.firstTagList, id: \.self) { tag in
                DoodlePill(label: tag, fill: theme.creamDeep)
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
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
            ForEach(photos, id: \.id) { photo in
                Button {
                    fullScreenPhoto = photo
                } label: {
                    TravelPhotoThumbnail(photoID: photo.id, updatedAt: photo.updatedAt)
                        .aspectRatio(1, contentMode: .fit)
                        .clipShape(shape)
                        .overlay(shape.stroke(ink, lineWidth: isClassic ? 0 : 2.5))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("看這張照片")
            }
            if isAddingPhoto {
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
        let tag = newFirstTag.trimmingCharacters(in: .whitespacesAndNewlines)
        newFirstTag = ""
        guard !tag.isEmpty else { return }
        let before = place.firstTags
        place.setFirstTags(place.firstTagList + [tag])
        guard place.firstTags != before else { return }
        place.updatedAt = Date()
        place.trip?.updatedAt = Date()
        try? modelContext.save()
    }

    /// onChange：內容真的變了才寫回 model；save 留到 onSubmit／onDisappear。
    private func updateQuote(_ newValue: String) {
        let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != place.quote else { return }
        place.quote = trimmed
        place.updatedAt = Date()
        place.trip?.updatedAt = Date()
    }

    private func saveIfNeeded() {
        updateQuote(quote)
        guard modelContext.hasChanges else { return }
        try? modelContext.save()
    }

    /// 單張加照片：loadTransferable → TravelPhotoMetadata（只記 takenAt）→
    /// DiaryPhotoCompressor（背景）→ TravelPhoto 插進這個地點。
    private func addPhoto(_ item: PhotosPickerItem) {
        isAddingPhoto = true
        Task {
            defer {
                isAddingPhoto = false
                pickerItem = nil
            }
            guard let raw = try? await item.loadTransferable(type: Data.self) else { return }
            // EXIF 要在壓縮前讀（壓縮會剝掉）；純 CPU，丟背景。
            let metadata = await Task.detached(priority: .userInitiated) {
                TravelPhotoMetadata.extract(from: raw)
            }.value
            guard let compressed = await DiaryPhotoCompressor.compressInBackground(raw) else { return }
            let photo = TravelPhoto(
                place: place,
                imageData: compressed,
                takenAt: metadata?.takenAtLocal,
                sortOrder: place.photos?.count ?? 0
            )
            modelContext.insert(photo)
            place.updatedAt = Date()
            place.trip?.updatedAt = Date()
            try? modelContext.save()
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

// MARK: - 簡易換行排版（「第一次」pill 列）

/// 由左到右排、放不下就換行的最小 Layout（iOS 16+），給短 pill 列用。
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

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: .unspecified)
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
