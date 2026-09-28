import SwiftUI
import SwiftData
import PhotosUI

/// 1.15 旅行回憶：地點卡（PlaceCard artboard，.sheet、presentationDetents [.large]）。
/// 大回憶章（gold）＋地名＋行政區＋國旗＋「旅程名・yyyy.MM.dd」；「當時」年齡貼紙；
/// 「第一次」pill 列＋「＋ 加一個第一次」（alert 帶 TextField）；照片格 3 欄
/// （縮圖；右上「×」／長按／VoiceOver 動作「移除這張照片」；＋格 PhotosPicker 單張加照片）；
/// 「一句話回憶」TextField；「刪除這個地點」danger 鈕；隱私 caption。
/// 移除照片／刪地點都先 confirmationDialog，實際動作走 TravelPhotoRemoval（與旅程詳情共用）。
/// init 不碰 model：父層 `.sheet(item:)` 每次重繪都會重跑 init，地點若正被刪
/// （本機或 iCloud 鏡射）就會碰到已失效的物件；一句話回憶改在第一次出現時讀。
struct TravelPlaceCardView: View {
    let place: TravelPlace

    @Environment(\.modelContext) private var modelContext
    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var parentStyle
    /// 1.17 第 5 批：B／C 的照片格、「×」、「＋」格與虛線膠囊拿掉墨框、半透明（§3、§5.2）。
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens
    @Environment(\.dismiss) private var dismiss
    @Query private var allProfiles: [UserProfile]

    @State private var quote = ""
    /// 一句話回憶只從 model 讀一次（@State 跨父層重繪保留，不會被重設）。
    @State private var hasLoadedQuote = false
    /// 開卡時載入的那一份：saveIfNeeded 只在「使用者真的改過」（≠ loadedQuote）才寫回，
    /// 不拿舊值去比 model 現值——卡開著時 model 可能被另一位家長的 pull 更新。
    @State private var loadedQuote = ""
    @State private var showAddFirstAlert = false
    @State private var newFirstTag = ""
    @State private var pickerItem: PhotosPickerItem?
    @State private var isAddingPhoto = false
    @State private var addPhotoError: AddPhotoError?
    @State private var fullScreenPhoto: TravelPhoto?
    /// 照片格長按／VoiceOver 選了「移除這張照片」→ 先問一次。
    @State private var pendingPhotoRemoval: TravelPhoto?
    /// 全螢幕看圖裡按了移除：等 cover 收完（onDismiss）再真的刪，
    /// 避免 cover 還在收場動畫時 body 碰到已刪的 model。
    @State private var removeAfterFullScreenDismiss: TravelPhoto?
    @State private var showDeletePlaceConfirm = false
    /// TravelPhotoRemoval save 失敗（已 rollback）→ alert「移除失敗」。
    @State private var showRemovalError = false
    /// 地點已刪：body 不再碰 place，立刻 dismiss（同旅程詳情 isDeleted）。
    @State private var isDeleted = false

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

    /// 本機刪了、或另一台裝置刪了再經 iCloud 鏡射合併進來：body 都不再碰 place。
    private var isGone: Bool { isDeleted || place.isDeleted }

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
        Group {
            if isGone {
                Color.clear
                    .background { DoodlePaperBackground() }
                    .presentationDetents([.large])
            } else {
                content
            }
        }
        // 1.16：另一位家長刪了這個地點／整趟旅行，引擎在背景 ModelActor 套用後主 context
        // 的 place 失效但 isDeleted 不會變 true——用引擎發佈的 id 把畫面關掉。
        .onChange(of: TravelShareStatus.shared.remoteDeletedIDs) { _, deleted in
            guard !isDeleted else { return }
            if deleted.contains(placeID) || tripID.map({ deleted.contains($0) }) == true {
                isDeleted = true
                dismiss()
            }
        }
    }

    /// 開卡時記下的 id（值拷貝，之後不再碰 place 也能比對）。
    private var placeID: UUID { place.id }
    private var tripID: UUID? { isGone ? nil : place.trip?.id }

    private var content: some View {
        ZStack {
            // 1.17：清爽繪本的暖灰色帶改畫在標題列後面、跟著標題列的高度（`StyleHeaderBand`）；
            // 背景固定 136pt 的色帶下緣原本切過「當時」。糖果貼紙、經典簡約不變。
            DoodlePaperBackground(
                showsBand: !StyleHeaderBand.isActive(parentStyle: parentStyle, visualStyle: visualStyle)
            )
            ScrollView {
                VStack(alignment: .leading, spacing: 15) {
                    header
                        .modifier(StyleHeaderBand(horizontalBleed: 20))
                    if !ageLabels.isEmpty {
                        section("當時") { ageStickers }
                    }
                    section("第一次") { firstTags }
                    section("照片") {
                        if photos.isEmpty {
                            Text("還沒有照片")
                                .parentFont(.doodleHandwrite(14))
                                .parentInkSoft()
                        }
                        photoGrid
                        if isAtPhotoCap {
                            Text("這趟已經很豐富了！一趟最多 \(TravelTrip.maxPhotosPerTrip) 張照片。")
                                .parentFont(.doodleHandwrite(13))
                                .parentInkSoft()
                        }
                    }
                    section("一句話回憶") { quoteField }
                    if !Self.hideDestructiveForScreenshot {
                        deletePlaceButton
                    }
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
        .confirmationDialog(
            "移除這張照片？",
            isPresented: Binding(
                get: { pendingPhotoRemoval != nil },
                set: { if !$0 { pendingPhotoRemoval = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingPhotoRemoval
        ) { photo in
            Button("移除", role: .destructive) { removePhoto(photo) }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("這張照片會從這個地點移除，你相簿裡的原始照片不受影響。")
        }
        .confirmationDialog(
            "刪除這個地點？",
            isPresented: $showDeletePlaceConfirm,
            titleVisibility: .visible
        ) {
            Button("刪除", role: .destructive) { deletePlace() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("這個地點的照片與回憶章會一起移除。")
        }
        .alert("移除失敗", isPresented: $showRemovalError) {
            Button("好", role: .cancel) {}
        } message: {
            Text("儲存資料時發生錯誤，請重試。")
        }
        // 一句話回憶：打字期間只動 @State，寫回 model＋bump updatedAt 留到
        // saveIfNeeded()（onSubmit／onDisappear 各一次）——否則每個字元都會
        // 觸發 autosave＋CloudKit 匯出，trip.updatedAt 也是迷你地圖快照 key。
        .onAppear { loadQuoteIfNeeded() }
        .onDisappear { saveIfNeeded() }
        .fullScreenCover(item: $fullScreenPhoto, onDismiss: {
            // 全螢幕看圖裡確認過的移除：cover 收完才動 model。
            if let photo = removeAfterFullScreenDismiss {
                removeAfterFullScreenDismiss = nil
                removePhoto(photo)
            }
        }) { photo in
            TravelFullPhotoView(photo: photo, isRemoveDisabled: isAddingPhoto) {
                removeAfterFullScreenDismiss = photo
            }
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
                        parentStyle == .classic
                            ? Color.secondary.opacity(0.5)
                            : (visualStyle.isLegacyLook ? theme.ink : tokens.inkSoft),
                        style: StrokeStyle(lineWidth: visualStyle.isLegacyLook || parentStyle == .classic ? 2 : 1.5, dash: [5, 4])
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
        let photoCount = photos.count
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
            ForEach(Array(photos.enumerated()), id: \.element.id) { index, photo in
                ZStack(alignment: .topTrailing) {
                    Button {
                        fullScreenPhoto = photo
                    } label: {
                        TravelPhotoThumbnail(photoID: photo.id, updatedAt: photo.updatedAt, imageFetchedAt: photo.imageFetchedAt)
                            .aspectRatio(1, contentMode: .fit)
                            .modifier(DoodlePhotoFrame(shape: shape, legacyLineWidth: 2.5))
                    }
                    .buttonStyle(.plain)
                    // 不小心加進來的照片可以拿掉：右上「×」／長按／VoiceOver 動作
                    // 「移除這張照片」→ 先問一次。加照片進行中先停用（addPhoto 的
                    // Task 回來會對 place 寫欄位，不讓地點／照片在這期間被動）。
                    .contextMenu {
                        Button(role: .destructive) {
                            pendingPhotoRemoval = photo
                        } label: {
                            Label("移除這張照片", systemImage: "trash")
                        }
                        .disabled(isAddingPhoto)
                    }
                    .accessibilityLabel(String(localized: "第 \(index + 1) 張照片，共 \(photoCount) 張"))
                    .accessibilityHint(String(localized: "全螢幕檢視"))
                    .accessibilityAction(named: Text("移除這張照片")) {
                        guard !isAddingPhoto else { return }
                        pendingPhotoRemoval = photo
                    }
                    removePhotoBadge(photo)
                }
            }
            if isAtPhotoCap {
                // 軟上限：不放「＋」格（正向口吻在下方 caption）。
                EmptyView()
            } else if isStyled {
                // 1.17 B／C：實色次要色虛線格（1.16 是墨框／60% 透明虛線）。
                if isAddingPhoto {
                    StyleAddTile(cornerRadius: 12, systemName: nil)
                        .aspectRatio(1, contentMode: .fit)
                        .accessibilityLabel("星寶在整理照片…")
                } else {
                    PhotosPicker(selection: $pickerItem, matching: .images, photoLibrary: .shared()) {
                        StyleAddTile(cornerRadius: 12, iconSize: 24)
                            .aspectRatio(1, contentMode: .fit)
                    }
                    .accessibilityLabel("加照片")
                }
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

    /// 照片格右上的「×」（同新增旅行草稿 draftPhotoCell 的樣式）：視覺 24pt 貼在
    /// 角落內縮 4pt，命中 44pt 往格子內延伸、全部落在格子裡（不壓到相鄰格、也不
    /// 靠 LazyVGrid 外的區域能不能被點）。VoiceOver 不另列這顆鈕——照片格已有
    /// 「移除這張照片」自訂動作，免得每張照片要滑兩個元素。
    @ViewBuilder
    private func removePhotoBadge(_ photo: TravelPhoto) -> some View {
        if isStyled {
            // 1.17 B／C：白圓「×」（B 小柔影、C 細邊），停用時換實色停用樣式（不半透明）。
            Button {
                pendingPhotoRemoval = photo
            } label: {
                StyleCircleFace(systemName: "xmark", diameter: 24, iconSize: 11)
                    .frame(width: 44, height: 44, alignment: .topTrailing)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(4)
            .disabled(isAddingPhoto)
            .accessibilityHidden(true)
        } else {
            legacyRemovePhotoBadge(photo)
        }
    }

    private var isStyled: Bool { parentStyle != .classic && !visualStyle.isLegacyLook }

    private func legacyRemovePhotoBadge(_ photo: TravelPhoto) -> some View {
        let isClassic = parentStyle == .classic
        return Button {
            pendingPhotoRemoval = photo
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 11, weight: .heavy))
                .foregroundStyle(isClassic ? Color.white : theme.ink)
                .frame(width: 24, height: 24)
                .background(Circle().fill(isClassic ? Color.appDanger : theme.paper))
                .overlay(Circle().stroke(isClassic ? Color.clear : theme.ink, lineWidth: 2))
                .frame(width: 44, height: 44, alignment: .topTrailing)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(4)
        .disabled(isAddingPhoto)
        .opacity(isAddingPhoto ? 0.5 : 1)
        .accessibilityHidden(true)
    }

    // MARK: ⑤ 一句話回憶

    private var quoteField: some View {
        TextField("寫一句那天的回憶…", text: $quote)
            .parentFont(.doodleHandwrite(16))
            .parentInk()
            // 直接放在頁面背景上（沒有外層卡）：B 改白底輸入框（見 doodleFieldBox）。
            .doodleFieldBox(onPage: true)
            .submitLabel(.done)
            .onSubmit { saveIfNeeded() }
    }

    // MARK: ⑥ 刪除這個地點（同旅程詳情的「刪除這趟旅行」）

    /// 行銷截圖（`-screenshotMode -screenshotHideDestructive`）不拍紅色刪除鈕；正式版恆為 false。
    #if DEBUG
    private static let hideDestructiveForScreenshot: Bool = {
        let args = ProcessInfo.processInfo.arguments
        return args.contains("-screenshotMode") && args.contains("-screenshotHideDestructive")
    }()
    #else
    private static let hideDestructiveForScreenshot = false
    #endif

    private var deletePlaceButton: some View {
        Button(role: .destructive) {
            showDeletePlaceConfirm = true
        } label: {
            Label("刪除這個地點", systemImage: "trash")
                .parentFont(.doodleHandwrite(17))
        }
        .buttonStyle(.doodle(.danger, fullWidth: true))
        // 加照片進行中停用：addPhoto 的 Task 回來會對這個 place 建關係、寫欄位。
        .disabled(isAddingPhoto)
        // B／C 的停用外觀交給 DoodleButtonStyle，不再疊一層半透明（§5.2）。
        .opacity(isAddingPhoto && !isStyled ? 0.5 : 1)
        // 與上方「一句話回憶」輸入框拉開（鍵盤彈出時這顆正好在拇指區），降低誤觸。
        .padding(.top, 24)
        // 硬陰影的右側補位只留給經典簡約兩條路（B／C 是柔影）。
        .padding(.trailing, isStyled ? 0 : DoodleTokens.shadowOffset.width)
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
        guard TravelPhotoRemoval.placeExists(placeID, in: modelContext) else { return }
        let before = place.firstTags
        place.setFirstTags(tags)
        guard place.firstTags != before else { return }
        place.updatedAt = Date()
        place.trip?.updatedAt = Date()
        do {
            try modelContext.save()
            TravelShareEngine.poke(.localChange)
        } catch {
            modelContext.rollback()
        }
    }

    /// 一句話回憶只在第一次出現時從 model 讀一次；hasLoadedQuote 是 @State，
    /// 父層重繪重跑 init 也不會再讀、也不會把打到一半的字沖掉。
    private func loadQuoteIfNeeded() {
        guard !hasLoadedQuote, !isGone else { return }
        hasLoadedQuote = true
        quote = place.quote
        loadedQuote = place.quote
    }

    /// 一句話回憶：只在這裡寫回 model（使用者真的改過——與開卡時載入的 loadedQuote
    /// 不同——才寫回並 bump updatedAt；沒改而 model 已被遠端更新就留遠端的）。
    /// 寫之前先用 id 重抓一次：地點可能已被另一位家長刪掉（主 context 物件失效）。
    private func saveIfNeeded() {
        guard hasLoadedQuote, !isGone else { return }
        let trimmed = quote.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed != loadedQuote {
            guard TravelPhotoRemoval.placeExists(placeID, in: modelContext) else { return }
            if trimmed != place.quote {
                place.quote = trimmed
                place.updatedAt = Date()
                place.trip?.updatedAt = Date()
            }
            loadedQuote = trimmed
        }
        guard modelContext.hasChanges else { return }
        do {
            try modelContext.save()
            // 1.16：一句話回憶存好 → 家庭共享引擎排一輪 push。
            TravelShareEngine.poke(.localChange)
        } catch {
            modelContext.rollback()
        }
    }

    /// 移除一張照片（confirmationDialog 已確認）：刪 model、bump updatedAt、
    /// 封面重算、清縮圖快取全在 TravelPhotoRemoval；失敗已 rollback → alert。
    private func removePhoto(_ photo: TravelPhoto) {
        do {
            try TravelPhotoRemoval.removePhoto(photo, in: modelContext)
        } catch {
            showRemovalError = true
        }
    }

    /// 刪除這個地點（cascade 刪照片；旅程保留）。先標 isDeleted 讓 body 不再碰
    /// place，失敗再復原並提示。
    private func deletePlace() {
        // 鈕已停用；再守一次，addPhoto 的 Task 回來不會對已刪的 place 寫東西。
        guard !isAddingPhoto, !isGone else { return }
        saveIfNeeded()
        isDeleted = true
        do {
            try TravelPhotoRemoval.removePlace(place, in: modelContext)
            dismiss()
        } catch {
            isDeleted = false
            showRemovalError = true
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
            // 兩次 await 期間地點可能已經不在了（本機刪地點鈕雖已停用，iCloud 鏡射
            // 仍可能刪掉）：不對已刪的 place 建關係、寫欄位——iOS 18+ 會踩到
            // SwiftData「backing data could no longer be found」，最好也是留孤兒照片。
            guard !isGone, TravelPhotoRemoval.placeExists(placeID, in: modelContext) else { return }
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
                TravelShareEngine.poke(.localChange)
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
    /// 地點卡正在加照片：先不讓移除（呼叫端的 addPhoto Task 回來會對 place 寫欄位）。
    var isRemoveDisabled = false
    /// 底部「移除這張照片」確認後呼叫（呼叫端等 cover 收完再真的刪）。
    var onRemove: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @State private var image: UIImage?
    @State private var showRemoveConfirm = false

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
            // 右上只留「關閉」：關圖時慣性伸向右上角，破壞性的移除不放旁邊。
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(.white.opacity(0.9))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("關閉")
            .padding(.top, 8)
            .padding(.trailing, 12)
        }
        .overlay(alignment: .bottom) {
            // 移除放畫面底部中央（相簿 app 慣例），帶文字、離「關閉」遠，不會順手誤按。
            Button {
                showRemoveConfirm = true
            } label: {
                Label("移除這張照片", systemImage: "trash")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18)
                    .frame(minHeight: 44)
                    .background(Capsule().fill(.white.opacity(0.18)))
                    .contentShape(Capsule())
            }
            .disabled(isRemoveDisabled)
            .opacity(isRemoveDisabled ? 0.5 : 1)
            .padding(.bottom, 24)
        }
        .onTapGesture { dismiss() }
        .confirmationDialog(
            "移除這張照片？",
            isPresented: $showRemoveConfirm,
            titleVisibility: .visible
        ) {
            Button("移除", role: .destructive) {
                onRemove()
                dismiss()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("這張照片會從這個地點移除，你相簿裡的原始照片不受影響。")
        }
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
