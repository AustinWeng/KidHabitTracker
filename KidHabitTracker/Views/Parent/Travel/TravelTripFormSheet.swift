import SwiftUI
import SwiftData
import PhotosUI
import CoreLocation

// MARK: - 旅行回憶：新增旅行／加照片到既有旅行（sheet，1.15）
//
// 結構照 GrowthRecordFormSheet：NavigationStack＋DoodlePaperBackground＋
// parentToolbarBackground；toolbar 左 xmark 金圓鈕、principal 標題、右
// DoodleToolbarTextButton「儲存」（gold）。
//
// 流程：旅行名稱＋日期 → 誰一起去（小孩 chip 多選）→「選照片」PhotosPicker
// （最多 40 張）→ TravelImportService 在背景讀 EXIF／壓縮／聚類／查地名 →
// 「找到 N 個地點」草稿列（可改名、可換地點）＋「K 張照片沒有位置資訊」
// banner（手動選地點）→ 儲存＝一次寫入 TravelTrip／TravelPlace／TravelPhoto。
//
// 鐵則：不做進度百分比（只顯示「第 k／n 張」）、不做上傳／分享、口吻正向；
// 縮圖從記憶體裡的壓縮 Data 產生，不碰 SwiftData 的 imageData。

struct TravelTripFormSheet: View {
    let family: Family
    /// nil = 新增；非 nil = 把照片加進既有旅行（標題／日期／參加者預填且可改）。
    let trip: TravelTrip?
    var onSaved: () -> Void

    init(family: Family, trip: TravelTrip? = nil, onSaved: @escaping () -> Void) {
        self.family = family
        self.trip = trip
        self.onSaved = onSaved
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        _title = State(initialValue: trip?.title ?? "")
        _startDate = State(initialValue: trip?.startDate ?? today)
        _endDate = State(initialValue: trip?.endDate ?? today)
        _datesEdited = State(initialValue: trip != nil)
        let kids = TravelTripFormSheet.children(of: family)
        let preselected: Set<UUID>
        if let trip {
            preselected = Set(trip.participantUUIDs)
        } else {
            preselected = Set(kids.map(\.id))
        }
        _selectedKidIds = State(initialValue: preselected)
    }

    #if DEBUG
    /// 截圖／Preview 用：一開就載入示範草稿（沖繩三個地點＋兩張沒位置）。
    init(family: Family, trip: TravelTrip? = nil, demoImport: Bool, onSaved: @escaping () -> Void) {
        self.init(family: family, trip: trip, onSaved: onSaved)
        _loadDemoOnAppear = State(initialValue: demoImport)
    }
    #endif

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var parentStyle

    @State private var title: String
    @State private var startDate: Date
    @State private var endDate: Date
    /// 使用者動過日期就不再用匯入結果自動改。
    @State private var datesEdited: Bool
    /// 上一次由匯入結果自動填入的起訖；onChange 是非同步觸發的，靠旗標擋不住，
    /// 改成「新值和自動填的值不同」才算使用者改過。
    @State private var autoFilledStart: Date?
    @State private var autoFilledEnd: Date?
    @State private var selectedKidIds: Set<UUID>

    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var isImporting = false
    @State private var progressCurrent = 0
    @State private var progressTotal = 0
    @State private var places: [TravelDraftPlace] = []
    @State private var unlocated: [TravelDraftPhoto] = []
    @State private var skippedCount = 0
    /// 縮圖：地點 id → 第一張照片；沒位置的照片 id → 自己。
    @State private var thumbnails: [UUID: UIImage] = [:]
    @State private var pickTarget: PickTarget?
    @State private var showSaveError = false
    @State private var loadDemoOnAppear = false

    private enum PickTarget: Identifiable {
        case place(UUID)
        case unlocated

        var id: String {
            switch self {
            case .place(let id): return id.uuidString
            case .unlocated: return "unlocated"
            }
        }
    }

    // MARK: 衍生值

    private var children: [UserProfile] {
        TravelTripFormSheet.children(of: family)
    }

    static func children(of family: Family) -> [UserProfile] {
        (family.profiles ?? [])
            .filter { $0.role == .child }
            .sorted { a, b in
                if a.createdAt != b.createdAt { return a.createdAt < b.createdAt }
                return a.id.uuidString < b.id.uuidString
            }
    }

    private var isEditingExisting: Bool { trip != nil }

    private var totalPhotoCount: Int {
        places.reduce(0) { $0 + $1.photos.count } + unlocated.count
    }

    private var canSave: Bool {
        if isImporting { return false }
        return isEditingExisting || !places.isEmpty
    }

    private var navTitle: String {
        if let trip {
            let name = trip.title.isEmpty ? String(localized: "這趟旅行") : trip.title
            return String(localized: "加照片到\(name)")
        }
        return String(localized: "新增旅行")
    }

    /// 儲存時若沒填名稱：第一個地點的行政區＋「之旅」。
    private var defaultTitle: String {
        if let first = places.first {
            let region = [first.adminArea, first.locality, first.name].first { !$0.isEmpty } ?? ""
            if !region.isEmpty { return String(localized: "\(region)之旅") }
        }
        return String(localized: "我們的旅行")
    }

    // MARK: Body

    var body: some View {
        NavigationStack {
            ZStack {
                DoodlePaperBackground()
                ScrollView {
                    VStack(spacing: 18) {
                        titleDateCard
                        participantsCard
                        photosCard
                        if !unlocated.isEmpty {
                            unlocatedBanner
                        }
                        Text("照片與地點只會存在這台裝置和你的 iCloud，不會上傳給我們。")
                            .parentFont(.doodleHandwrite(12))
                            .parentInkSoft()
                            .multilineTextAlignment(.center)
                            .lineSpacing(3)
                            .padding(.horizontal, 8)
                            .padding(.bottom, 8)
                    }
                    .padding(20)
                }
                .scrollDismissesKeyboard(.interactively)
            }
            .navigationBarTitleDisplayMode(.inline)
            .parentToolbarBackground()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    DoodleNavCircleButton(systemName: "xmark", accessibility: String(localized: "取消")) {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .principal) {
                    Text(navTitle)
                        .parentFont(.doodleTitle(20))
                        .parentInk()
                        .lineLimit(1)
                }
                ToolbarItem(placement: .confirmationAction) {
                    DoodleToolbarTextButton(text: String(localized: "儲存"), fill: theme.gold) {
                        save()
                    }
                    .disabled(!canSave)
                }
            }
            .alert("儲存失敗", isPresented: $showSaveError) {
                Button("好", role: .cancel) {}
            } message: {
                Text("儲存資料時發生錯誤，請重試。")
            }
            .sheet(item: $pickTarget) { target in
                TravelPickPlaceSheet(
                    initialQuery: pickInitialQuery(for: target),
                    contextThumbnails: pickContextThumbnails(for: target)
                ) { picked in
                    apply(picked, to: target)
                }
            }
            .onChange(of: pickerItems) { _, newItems in
                startImport(newItems)
            }
            .onChange(of: startDate) { _, newValue in
                if newValue != autoFilledStart { datesEdited = true }
                if endDate < newValue { endDate = newValue }
            }
            .onChange(of: endDate) { _, newValue in
                if newValue != autoFilledEnd { datesEdited = true }
            }
            .onAppear {
                #if DEBUG
                if loadDemoOnAppear
                    || ProcessInfo.processInfo.arguments.contains("-screenshotTravelDemoImport") {
                    loadDemoOnAppear = false
                    applyDemoDrafts()
                }
                #endif
            }
        }
    }

    // MARK: 旅行名稱＋日期（cream 卡）

    private func formLabel(_ text: String) -> some View {
        Text(text)
            .parentFont(.doodleHandwrite(15))
            .parentInkSoft()
    }

    private var titleDateCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            formLabel(String(localized: "旅行名稱"))
            TextField(String(localized: "例如：沖繩親子遊"), text: $title)
                .parentFont(.doodleHandwrite(16))
                .parentInk()
                .doodleFieldBox(fill: theme.cream)
                .accessibilityLabel(String(localized: "旅行名稱"))
            formLabel(String(localized: "日期"))
                .padding(.top, 4)
            HStack(spacing: 8) {
                DatePicker(
                    String(localized: "開始日期"),
                    selection: $startDate,
                    displayedComponents: .date
                )
                .labelsHidden()
                .datePickerStyle(.compact)
                .tint(theme.primary)
                .frame(maxWidth: .infinity)
                Text("–")
                    .parentFont(.doodleHandwrite(18))
                    .parentInkSoft()
                DatePicker(
                    String(localized: "結束日期"),
                    selection: $endDate,
                    in: startDate...,
                    displayedComponents: .date
                )
                .labelsHidden()
                .datePickerStyle(.compact)
                .tint(theme.primary)
                .frame(maxWidth: .infinity)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle(background: theme.cream)
        .padding(.trailing, DoodleTokens.shadowOffset.width)
        .padding(.bottom, DoodleTokens.shadowOffset.height)
    }

    // MARK: 誰一起去（paper 卡，小孩 chip 多選）

    private var participantsCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            formLabel(String(localized: "誰一起去"))
            if children.isEmpty {
                Text("還沒有小孩的資料，先到設定新增吧。")
                    .parentFont(.doodleHandwrite(14))
                    .parentInkSoft()
            } else {
                TravelChipFlow(spacing: 12) {
                    ForEach(children, id: \.id) { child in
                        kidChip(child)
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle(background: theme.paper)
        .padding(.trailing, DoodleTokens.shadowOffset.width)
        .padding(.bottom, DoodleTokens.shadowOffset.height)
    }

    private func kidChip(_ child: UserProfile) -> some View {
        let selected = selectedKidIds.contains(child.id)
        let classic = parentStyle == .classic
        return Button {
            if selected {
                selectedKidIds.remove(child.id)
            } else {
                selectedKidIds.insert(child.id)
            }
        } label: {
            HStack(spacing: 8) {
                AvatarView(name: child.name, iconName: child.avatarName, size: 24,
                           showLabel: false, imageData: child.avatarImageData)
                Text(child.name)
                    .parentFont(.doodleHandwrite(16))
                    .parentInk()
                    .lineLimit(1)
                Image(systemName: "checkmark")
                    .font(.system(size: 12, weight: .heavy))
                    .foregroundStyle(selected ? Color.white : Color.clear)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(selected ? theme.primary : (classic ? ParentClassicColors.fieldFill : theme.paper)))
                    .overlay(Circle().stroke(classic ? Color.clear : theme.ink, lineWidth: 2))
            }
            .padding(.leading, 4)
            .padding(.trailing, 10)
            .padding(.vertical, 4)
            .frame(minHeight: 44)
            .background(
                Capsule().fill(
                    classic
                        ? (selected ? theme.primary.opacity(0.15) : ParentClassicColors.fieldFill)
                        : (selected ? theme.creamDeep : theme.paper)
                )
            )
            .overlay(Capsule().stroke(classic ? Color.clear : theme.ink, lineWidth: 2))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityLabel(child.name)
        .accessibilityHint(selected ? String(localized: "已選，點一下取消") : String(localized: "點一下加入"))
    }

    // MARK: 照片（cream 卡）

    private var photosCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    if places.isEmpty && !isImporting {
                        Text("照片")
                            .parentFont(.doodleTitle(17))
                            .parentInk()
                        Text("選幾張旅行照片，我會幫你找出去過的地方。")
                            .parentFont(.doodleHandwrite(12))
                            .parentInkSoft()
                    } else {
                        Text("找到 \(places.count) 個地點")
                            .parentFont(.doodleTitle(17))
                            .parentInk()
                        Text(photoCountCaption)
                            .parentFont(.doodleHandwrite(12))
                            .parentInkSoft()
                    }
                }
                Spacer(minLength: 0)
                PhotosPicker(
                    selection: $pickerItems,
                    maxSelectionCount: 40,
                    matching: .images,
                    photoLibrary: .shared()
                ) {
                    // iOS 27 SDK：label closure 是 Sendable，不能讀 @Environment——
                    // 交給自帶 Environment 的小元件。
                    TravelSmallGhostButtonLabel(text: String(localized: "選照片"), systemName: "photo")
                }
                .disabled(isImporting)
                .opacity(isImporting ? 0.5 : 1)
                .accessibilityLabel(String(localized: "選照片"))
            }
            if isImporting {
                importingRow
            } else if !places.isEmpty {
                VStack(spacing: 0) {
                    ForEach(places) { place in
                        placeRow(place)
                        if place.id != places.last?.id {
                            DoodleDashedLine()
                        }
                    }
                }
                .padding(.top, 6)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle(background: theme.cream)
        .padding(.trailing, DoodleTokens.shadowOffset.width)
        .padding(.bottom, DoodleTokens.shadowOffset.height)
    }

    private var photoCountCaption: String {
        if unlocated.isEmpty {
            return String(localized: "共 \(totalPhotoCount) 張")
        }
        return String(localized: "共 \(totalPhotoCount) 張・\(unlocated.count) 張沒有位置")
    }

    private var importingRow: some View {
        HStack(spacing: 14) {
            ProgressView()
                .tint(theme.ink)
                .controlSize(.large)
            VStack(alignment: .leading, spacing: 3) {
                Text("星寶正在看照片裡去了哪裡…")
                    .parentFont(.doodleHandwrite(16))
                    .parentInk()
                if progressTotal > 0 {
                    Text("第 \(progressCurrent)／\(progressTotal) 張")
                        .parentFont(.doodleHandwrite(13))
                        .parentInkSoft()
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }

    private func placeRow(_ place: TravelDraftPlace) -> some View {
        HStack(spacing: 12) {
            placeThumbnail(place)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    TextField(String(localized: "地名"), text: nameBinding(for: place.id))
                        .parentFont(.doodleHandwrite(16))
                        .parentInk()
                        .submitLabel(.done)
                        .accessibilityLabel(String(localized: "地名"))
                    Image(systemName: "pencil")
                        .font(.system(size: 13, weight: .bold))
                        .parentInkSoft()
                        .accessibilityHidden(true)
                }
                Text("\(dateText(place.visitedAt))・\(place.photos.count) 張照片")
                    .parentFont(.doodleHandwrite(13))
                    .parentInkSoft()
            }
            Button {
                pickTarget = .place(place.id)
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .heavy))
                    .parentInkSoft(0.7)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.trailing, -10)
            .accessibilityLabel(String(localized: "換地點"))
        }
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private func placeThumbnail(_ place: TravelDraftPlace) -> some View {
        if let image = thumbnails[place.id] {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(parentStyle == .classic ? Color.clear : theme.ink, lineWidth: 2)
                )
        } else {
            TravelStampView(name: place.name, dateText: nil, size: 44)
        }
    }

    private func nameBinding(for placeID: UUID) -> Binding<String> {
        Binding(
            get: { places.first { $0.id == placeID }?.name ?? "" },
            set: { newValue in
                guard let index = places.firstIndex(where: { $0.id == placeID }),
                      places[index].name != newValue else { return }
                places[index].name = newValue
                // 家長親手改過的地名，之後不再自動覆寫。
                places[index].geocodeStatus = .manual
            }
        )
    }

    /// 「7月21日」（zh-Hant／ja）、「Jul 21」（en）。
    private func dateText(_ date: Date) -> String {
        date.formatted(Date.FormatStyle().month(.abbreviated).day())
    }

    // MARK: 沒有位置的照片（orange banner）

    private var unlocatedBanner: some View {
        Button {
            pickTarget = .unlocated
        } label: {
            HStack(spacing: 12) {
                DoodleIconBadge(systemName: "mappin.and.ellipse", tint: theme.ink, fill: theme.paper)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(unlocated.count) 張照片沒有位置資訊")
                        .parentFont(.doodleHandwrite(16))
                        .parentInk()
                    Text("手動選地點")
                        .parentFont(.doodleHandwrite(13))
                        .parentInk()
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .heavy))
                    .parentInk()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .doodleCardStyle(background: theme.orange, classicBackground: theme.orange.opacity(0.45))
        .padding(.trailing, DoodleTokens.shadowOffset.width)
        .padding(.bottom, DoodleTokens.shadowOffset.height)
    }

    // MARK: 匯入

    private func startImport(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty, !isImporting else { return }
        isImporting = true
        progressCurrent = 0
        progressTotal = items.count
        let sources: [any TravelPhotoSource] = items.map { TravelPickerPhotoSource($0) }
        Task {
            let service = TravelImportService()
            let result = await service.importPhotos(sources) { current, total in
                progressCurrent = current
                progressTotal = total
            }
            merge(result)
            pickerItems = []
            isImporting = false
        }
    }

    private func merge(_ result: TravelImportResult) {
        places.append(contentsOf: result.places)
        unlocated.append(contentsOf: result.unlocated)
        skippedCount += result.skipped
        for place in result.places {
            if let first = place.photos.first {
                loadThumbnail(key: place.id, data: first.compressed)
            }
        }
        for photo in result.unlocated {
            loadThumbnail(key: photo.id, data: photo.compressed)
        }
        autoFillDates()
    }

    /// 使用者沒動過日期時，用地點的造訪日補起訖。
    private func autoFillDates() {
        guard !datesEdited, !places.isEmpty else { return }
        let days = places.map(\.visitedAt)
        guard let earliest = days.min(), let latest = days.max() else { return }
        autoFilledStart = earliest
        autoFilledEnd = latest
        startDate = earliest
        endDate = latest
    }

    private func loadThumbnail(key: UUID, data: Data) {
        Task {
            let image = await Self.makeThumbnail(data)
            if let image {
                thumbnails[key] = image
            }
        }
    }

    nonisolated private static func makeThumbnail(_ data: Data) async -> UIImage? {
        await Task.detached(priority: .utility) {
            DiaryThumbnailCache.makeThumbnailData(from: data, maxPixelSize: 176).flatMap { UIImage(data: $0) }
        }.value
    }

    // MARK: 手動選地點回填

    private func pickInitialQuery(for target: PickTarget) -> String {
        switch target {
        case .place(let id):
            let name = places.first { $0.id == id }?.name ?? ""
            return name == TravelImportService.unnamedPlaceName ? "" : name
        case .unlocated:
            return ""
        }
    }

    private func pickContextThumbnails(for target: PickTarget) -> [UIImage] {
        switch target {
        case .place(let id):
            return thumbnails[id].map { [$0] } ?? []
        case .unlocated:
            return unlocated.compactMap { thumbnails[$0.id] }
        }
    }

    private func apply(_ picked: TravelPickedPlace, to target: PickTarget) {
        switch target {
        case .place(let id):
            guard let index = places.firstIndex(where: { $0.id == id }) else { return }
            places[index].name = picked.name
            places[index].countryCode = picked.countryCode
            places[index].adminArea = picked.adminArea
            places[index].locality = picked.locality
            places[index].latitude = picked.latitude
            places[index].longitude = picked.longitude
            places[index].geocodeStatus = .manual
        case .unlocated:
            guard !unlocated.isEmpty else { return }
            let photos = TravelImportService.sortedByTakenAt(unlocated)
            let localDate = photos.compactMap(\.localDateString).min()
            let visitedAt = TravelImportService.visitedDate(
                localDateString: localDate,
                fallback: photos.first?.takenAtLocal ?? startDate
            )
            let place = TravelDraftPlace(
                id: UUID(),
                name: picked.name,
                countryCode: picked.countryCode,
                adminArea: picked.adminArea,
                locality: picked.locality,
                latitude: picked.latitude,
                longitude: picked.longitude,
                visitedAt: visitedAt,
                photos: photos,
                geocodeStatus: .manual
            )
            places.append(place)
            if let first = photos.first, let image = thumbnails[first.id] {
                thumbnails[place.id] = image
            }
            unlocated = []
            autoFillDates()
        }
    }

    // MARK: 儲存

    private func save() {
        guard canSave else { return }
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: startDate)
        let end = max(start, calendar.startOfDay(for: endDate))
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = trimmedTitle.isEmpty ? defaultTitle : trimmedTitle
        let participantIDs = children.map(\.id).filter { selectedKidIds.contains($0) }

        let target: TravelTrip
        if let trip {
            target = trip
            var changed = false
            if trip.title != resolvedTitle { trip.title = resolvedTitle; changed = true }
            if trip.startDate != start { trip.startDate = start; changed = true }
            if trip.endDate != end { trip.endDate = end; changed = true }
            trip.setParticipants(participantIDs)
            if changed || !places.isEmpty { trip.updatedAt = Date() }
        } else {
            target = TravelTrip(
                family: family,
                title: resolvedTitle,
                startDate: start,
                endDate: end,
                participantIds: participantIDs
            )
            modelContext.insert(target)
        }

        var sortOrder = target.placeCount
        for draft in places {
            let place = TravelPlace(
                trip: target,
                name: draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? TravelImportService.unnamedPlaceName
                    : draft.name.trimmingCharacters(in: .whitespacesAndNewlines),
                countryCode: draft.countryCode,
                adminArea: draft.adminArea,
                locality: draft.locality,
                visitedAt: draft.visitedAt,
                sortOrder: sortOrder,
                geocodeStatus: draft.geocodeStatus
            )
            place.setCoordinate(CLLocationCoordinate2D(latitude: draft.latitude, longitude: draft.longitude))
            sortOrder += 1
            modelContext.insert(place)
            for (index, photo) in draft.photos.enumerated() {
                let stored = TravelPhoto(
                    place: place,
                    imageData: photo.compressed,
                    takenAt: photo.takenAtLocal,
                    latitude: photo.latitude,
                    longitude: photo.longitude,
                    sortOrder: index
                )
                modelContext.insert(stored)
            }
        }

        do {
            try modelContext.save()
        } catch {
            showSaveError = true
            return
        }
        onSaved()
        dismiss()
    }

    // MARK: DEBUG 示範草稿（-screenshotTravelDemoImport／Preview）

    #if DEBUG
    /// 沖繩親子遊：美麗海 4／萬座毛 3／國際通 5、沒位置 2 —— 與 AddTrip 設計稿同數字。
    private func applyDemoDrafts() {
        struct Spec {
            let name: String; let lat: Double; let lon: Double
            let locality: String; let day: Int; let count: Int
        }
        let specs = [
            Spec(name: String(localized: "美麗海水族館"), lat: 26.694, lon: 127.878, locality: String(localized: "本部町"), day: 21, count: 4),
            Spec(name: String(localized: "萬座毛"), lat: 26.505, lon: 127.851, locality: String(localized: "恩納村"), day: 22, count: 3),
            Spec(name: String(localized: "那霸國際通"), lat: 26.215, lon: 127.687, locality: String(localized: "那霸市"), day: 23, count: 5),
        ]
        let calendar = Calendar.current
        func day(_ d: Int) -> Date {
            calendar.date(from: DateComponents(year: 2025, month: 7, day: d)) ?? Date()
        }
        func photos(_ n: Int, day d: Int, lat: Double?, lon: Double?) -> [TravelDraftPhoto] {
            (0..<n).map { k in
                TravelDraftPhoto(
                    id: UUID(),
                    compressed: DiaryComposeView.demoGradientPhotoData() ?? Data(),
                    takenAtLocal: calendar.date(byAdding: .hour, value: 10 + k, to: day(d)),
                    localDateString: String(format: "2025-07-%02d", d),
                    latitude: lat,
                    longitude: lon
                )
            }
        }
        let drafts = specs.map { spec in
            TravelDraftPlace(
                id: UUID(),
                name: spec.name,
                countryCode: "JP",
                adminArea: String(localized: "沖繩縣"),
                locality: spec.locality,
                latitude: spec.lat,
                longitude: spec.lon,
                visitedAt: day(spec.day),
                photos: photos(spec.count, day: spec.day, lat: spec.lat, lon: spec.lon),
                geocodeStatus: .done
            )
        }
        if title.isEmpty { title = String(localized: "沖繩親子遊") }
        startDate = day(20)
        endDate = day(24)
        datesEdited = true
        merge(TravelImportResult(
            places: drafts,
            unlocated: photos(2, day: 23, lat: nil, lon: nil),
            skipped: 0
        ))
    }
    #endif
}

// MARK: - 小型 ghost 按鈕面（PhotosPicker 的 label）

/// 44pt 高的小型 .doodle(.ghost) 按鈕外觀，自帶 Environment 讀取，
/// 讓 Sendable 的 PhotosPicker label closure 不必碰外層的 theme。
struct TravelSmallGhostButtonLabel: View {
    let text: String
    var systemName: String? = nil

    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var parentStyle

    var body: some View {
        if parentStyle == .classic {
            HStack(spacing: 6) {
                if let systemName {
                    Image(systemName: systemName).font(.system(size: 14, weight: .semibold))
                }
                Text(text)
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(theme.primary)
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(theme.primary.opacity(0.15))
            )
        } else {
            HStack(spacing: 6) {
                if let systemName {
                    Image(systemName: systemName).font(.system(size: 15, weight: .bold))
                }
                Text(text)
                    .font(.doodleDisplay(16))
            }
            .foregroundStyle(theme.ink)
            .padding(.horizontal, 16)
            .frame(minHeight: 44)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(theme.paper)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(theme.ink, lineWidth: 2.5)
            )
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(theme.ink)
                    .offset(x: 2, y: 3)
            )
            .padding(.trailing, 2)
            .padding(.bottom, 3)
        }
    }
}

// MARK: - 換行排列（孩子 chip）

/// 從左到右排、放不下就換行的簡單 flow layout（chip 用）。
struct TravelChipFlow: Layout {
    var spacing: CGFloat = 12

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var maxX: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            maxX = max(maxX, x - spacing)
        }
        return CGSize(width: width == .infinity ? maxX : width, height: y + rowHeight)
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
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

// MARK: - Preview

#if DEBUG
private struct TravelTripFormPreviewHost: View {
    let demo: Bool

    var body: some View {
        let schema = Schema([
            Family.self, UserProfile.self, TaskTemplate.self,
            TaskAssignment.self, TaskInstance.self, Reward.self,
            RewardRedemption.self, StreakRecord.self, Achievement.self,
            LevelDefinition.self, GrowthRecord.self, PenaltyRecord.self,
            DiaryEntry.self,
            TravelTrip.self, TravelPlace.self, TravelPhoto.self,
        ])
        // swiftlint:disable:next force_try
        let container = try! ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)]
        )
        let context = container.mainContext
        let family = Family(name: "我的家庭", parentPIN: "0000")
        context.insert(family)
        let calendar = Calendar.current
        let jie = UserProfile(family: family, name: "阿倢", role: .child, avatarName: "face.smiling",
                              birthDate: calendar.date(from: DateComponents(year: 2018, month: 7, day: 15)))
        let pei = UserProfile(family: family, name: "沛沛", role: .child, avatarName: "star.circle.fill",
                              birthDate: calendar.date(from: DateComponents(year: 2022, month: 3, day: 10)))
        context.insert(jie)
        context.insert(pei)
        return TravelTripFormSheet(family: family, demoImport: demo, onSaved: {})
            .modelContainer(container)
    }
}

#Preview("新增旅行・示範匯入") {
    TravelTripFormPreviewHost(demo: true)
}

#Preview("新增旅行・空") {
    TravelTripFormPreviewHost(demo: false)
}
#endif
