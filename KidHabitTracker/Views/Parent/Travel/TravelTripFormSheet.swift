import SwiftUI
import SwiftData
import PhotosUI
import CoreLocation
import MapKit

// MARK: - 旅行回憶：新增旅行／加照片到既有旅行（sheet，1.15）
//
// 結構照 GrowthRecordFormSheet：NavigationStack＋DoodlePaperBackground＋
// parentToolbarBackground；toolbar 左 xmark 金圓鈕、principal 標題、右
// DoodleToolbarTextButton「儲存」（gold）。
//
// 流程：旅行名稱＋日期 → 誰一起去（小孩 chip 多選）→「選照片」PhotosPicker
// （最多 40 張）→ TravelImportService 在背景讀 EXIF／壓縮／聚類／查地名 →
// 「找到 N 個地點」草稿列（可改名、可換地點；點列展開照片縮圖、每張右上
// 「×」逐張移除；長按／展開區「移除這個地點」）＋「K 張照片沒有位置資訊」
// banner（手動選地點；照片同樣可逐張移除）→ 儲存＝旅行本體在主 context 存好後，
// 地點＋照片交給 TravelTripSaver（背景 ModelActor）一次寫入，主執行緒不扛 40 個 blob。
// 草稿的移除操作是純函數 TravelDraftEditing（值型別進、值型別出）。
//
// 鐵則：不做進度百分比（只顯示「第 k／n 張」）、不做上傳／分享、口吻正向；
// 縮圖從記憶體裡的壓縮 Data 產生，不碰 SwiftData 的 imageData；
// 每趟照片軟上限 TravelTrip.maxPhotosPerTrip（iCloud 空間），到頂用正向口吻提示。

struct TravelTripFormSheet: View {
    /// 新旅行要掛的本機 Family.id（TravelTrip.familyId 值拷貝）。1.16 PR1 起旅行
    /// 住獨立的 Travel store、不再有 `family` 關係，所以這裡只拿 id、不拿 Family。
    let familyId: UUID?
    /// 可勾選的小孩，呼叫端用 `children(from:)` 從家庭的 profiles 過濾＋排序
    /// 後傳入（init 時就要知道，才能預設全選）。
    let children: [UserProfile]
    /// nil = 新增；非 nil = 把照片加進既有旅行（標題／日期／參加者預填且可改）。
    let trip: TravelTrip?
    var onSaved: () -> Void

    init(familyId: UUID?, children: [UserProfile], trip: TravelTrip? = nil, onSaved: @escaping () -> Void) {
        self.familyId = familyId
        self.children = children
        self.trip = trip
        self.onSaved = onSaved
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        _title = State(initialValue: trip?.title ?? "")
        _startDate = State(initialValue: trip?.startDate ?? today)
        _endDate = State(initialValue: trip?.endDate ?? today)
        _datesEdited = State(initialValue: trip != nil)
        let preselected: Set<UUID>
        if let trip {
            preselected = Set(trip.participantUUIDs)
        } else {
            preselected = Set(children.map(\.id))
        }
        _selectedKidIds = State(initialValue: preselected)
    }

    #if DEBUG
    /// 截圖／Preview 用：一開就載入示範草稿（沖繩三個地點＋兩張沒位置）。
    init(
        familyId: UUID?, children: [UserProfile], trip: TravelTrip? = nil,
        demoImport: Bool, onSaved: @escaping () -> Void
    ) {
        self.init(familyId: familyId, children: children, trip: trip, onSaved: onSaved)
        _loadDemoOnAppear = State(initialValue: demoImport)
    }
    #endif

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var parentStyle
    /// 1.17 第 5 批：B／C 的孩子 chip、縮圖框與「×」（§3、§5.2）；經典簡約兩條路不動。
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    private var isStyled: Bool { parentStyle != .classic && visualStyle != .classic }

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
    /// 反向地理編碼階段「第 k／m 個地方」；total 0 = 還在讀照片。
    @State private var geocodeCurrent = 0
    @State private var geocodeTotal = 0
    /// 背景 TravelTripSaver 寫入中：儲存鈕換 spinner、擋重複送出。
    @State private var isSaving = false
    /// 還有沒位置的照片時，儲存前先問一次「會被略過」。
    @State private var showSkipUnlocatedConfirm = false
    @State private var places: [TravelDraftPlace] = []
    @State private var unlocated: [TravelDraftPhoto] = []
    @State private var skippedCount = 0
    /// 縮圖：草稿照片 id → 176px 縮圖。地點列顯示第一張照片的縮圖；展開列／
    /// 沒位置 banner 逐張顯示（展開時才補產生，沒展開的地點只產第一張）。
    @State private var thumbnails: [UUID: UIImage] = [:]
    /// 展開顯示照片縮圖的地點列。
    @State private var expandedPlaceIDs: Set<UUID> = []
    /// 「移除這個地點」先問一次（連同照片）。
    @State private var pendingDraftPlaceRemoval: TravelDraftPlace?
    /// 匯入過至少一次：地點被移到 0 個時顯示「至少要有一個地點」。
    @State private var hasImported = false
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

    /// 從 profiles 挑出小孩並固定排序（createdAt → id）。呼叫端傳
    /// `family.profiles`（與 ProfilePickerView 同一口徑：family == nil 的孤兒
    /// profile——鏡射時序或 join rollback 殘骸——不會混進勾選清單），在開 sheet
    /// 時算好傳進 init。
    static func children(from profiles: [UserProfile]) -> [UserProfile] {
        // WP2：另一台裝置刪除、等家長決定的小孩不出現在勾選清單。
        let hidden = PendingChildDeletions.ids()
        return profiles
            .filter { $0.role == .child && !hidden.contains($0.id) }
            .sorted { a, b in
                if a.createdAt != b.createdAt { return a.createdAt < b.createdAt }
                return a.id.uuidString < b.id.uuidString
            }
    }

    private var isEditingExisting: Bool { trip != nil }

    /// 目前草稿的值型別快照（給 TravelDraftEditing 純函數用）。
    private var draftResult: TravelImportResult {
        TravelImportResult(places: places, unlocated: unlocated, skipped: skippedCount)
    }

    private var totalPhotoCount: Int {
        TravelDraftEditing.photoCount(of: draftResult)
    }

    /// 匯入過但地點被移光（沒位置的照片不算地點）：儲存鈕停用＋提示。
    private var showsNeedsPlaceHint: Bool {
        !isEditingExisting && hasImported && places.isEmpty && !isImporting
    }

    private var canSave: Bool {
        if isImporting || isSaving { return false }
        return isEditingExisting || !places.isEmpty
    }

    /// 這趟旅行還能再放幾張（既有照片＋這次草稿都算）。
    private var remainingPhotoSlots: Int {
        max(0, TravelTrip.maxPhotosPerTrip - (trip?.photoCount ?? 0) - totalPhotoCount)
    }

    private var isAtPhotoCap: Bool { remainingPhotoSlots == 0 }

    /// 手動選地點的搜尋偏好區域：這趟已有座標的地點 bounding region；沒有線索回 nil。
    private var searchRegion: MKCoordinateRegion? {
        var coordinates = places.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
        if let trip {
            coordinates += trip.sortedPlaces.compactMap(\.coordinate)
        }
        guard !coordinates.isEmpty else { return nil }
        return TravelMapGeometry.region(fitting: coordinates, paddingFraction: 0.5, minimumSpan: 1)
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
                        VStack(spacing: 4) {
                            Text("照片與地點只會存在這台裝置和你的 iCloud，不會上傳給我們。")
                            Text("每張照片約 0.5 MB，會使用你的 iCloud 空間。")
                        }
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
                    if isSaving {
                        ProgressView()
                            .tint(theme.ink)
                            .accessibilityLabel(String(localized: "儲存中…"))
                    } else {
                        DoodleToolbarTextButton(text: String(localized: "儲存"), fill: theme.gold) {
                            save()
                        }
                        .disabled(!canSave)
                    }
                }
            }
            .alert("儲存失敗", isPresented: $showSaveError) {
                Button("好", role: .cancel) {}
            } message: {
                Text("儲存資料時發生錯誤，請重試。")
            }
            .confirmationDialog(
                String(localized: "還有 \(unlocated.count) 張沒有位置的照片會被略過"),
                isPresented: $showSkipUnlocatedConfirm,
                titleVisibility: .visible
            ) {
                Button("仍要儲存") { performSave() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("先幫這些照片手動選地點，它們才會留在這趟旅行裡。")
            }
            .confirmationDialog(
                "移除這個地點？",
                isPresented: Binding(
                    get: { pendingDraftPlaceRemoval != nil },
                    set: { if !$0 { pendingDraftPlaceRemoval = nil } }
                ),
                titleVisibility: .visible,
                presenting: pendingDraftPlaceRemoval
            ) { place in
                Button("移除", role: .destructive) { removeDraftPlace(id: place.id) }
                Button("取消", role: .cancel) {}
            } message: { _ in
                Text("這個地點的照片會一起從這次匯入拿掉，之後可以再選一次。")
            }
            .interactiveDismissDisabled(isSaving)
            .sheet(item: $pickTarget) { target in
                TravelPickPlaceSheet(
                    initialQuery: pickInitialQuery(for: target),
                    contextThumbnails: pickContextThumbnails(for: target),
                    searchRegion: searchRegion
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
                // 1.17：B／C 的 `primary` 是淡色，日曆選中日看不清楚；改字色版（經典簡約逐值不變）。
                .tint(theme.primaryText)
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
                // 1.17：B／C 的 `primary` 是淡色，日曆選中日看不清楚；改字色版（經典簡約逐值不變）。
                .tint(theme.primaryText)
                .frame(maxWidth: .infinity)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle(background: theme.cream)
        .doodleShadowOffsetPadding()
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
        .doodleShadowOffsetPadding()
    }

    @ViewBuilder
    private func kidChip(_ child: UserProfile) -> some View {
        if isStyled {
            styledKidChip(child)
        } else {
            legacyKidChip(child)
        }
    }

    /// 1.17 B／C：可選取膠囊（選中 B 糖果色＋墨框、C 淡底＋按鈕色框；未選白底），
    /// 右側勾勾圓 B 墨色／C 按鈕色實心、未選是空心細圈。沒有墨框與硬陰影。
    private func styledKidChip(_ child: UserProfile) -> some View {
        let selected = selectedKidIds.contains(child.id)
        let candy = visualStyle == .candy
        let checkFill: Color = candy ? tokens.ink : tokens.button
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
                    .font(.styleBody(candy ? 15 : 14))
                    .foregroundStyle(selected && !candy ? tokens.text : tokens.ink)
                    .lineLimit(1)
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .heavy))
                    .foregroundStyle(selected ? Color.white : Color.clear)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(selected ? checkFill : Color.clear))
                    .overlay(Circle().strokeBorder(selected ? Color.clear : tokens.inkSoft, lineWidth: 1.5))
            }
            .padding(.leading, 5)
            .padding(.trailing, 10)
            .padding(.vertical, 4)
            .frame(minHeight: 44)
            .styleSelectable(Capsule(), isSelected: selected)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityLabel(child.name)
        .accessibilityHint(selected ? String(localized: "已選，點一下取消") : String(localized: "點一下加入"))
    }

    /// 1.8 經典簡約與 1.16 手繪 A，原樣。
    private func legacyKidChip(_ child: UserProfile) -> some View {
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
                // 用 frame 撐開而不放 Spacer：Spacer 會讓 HStack spacing 算兩次，
                // 白白吃掉 12pt——ja 標題就差這幾點被擠成孤字。
                .frame(maxWidth: .infinity, alignment: .leading)
                PhotosPicker(
                    selection: $pickerItems,
                    maxSelectionCount: min(40, max(1, remainingPhotoSlots)),
                    matching: .images,
                    photoLibrary: .shared()
                ) {
                    // iOS 27 SDK：label closure 是 Sendable，不能讀 @Environment——
                    // 交給自帶 Environment 的小元件。
                    TravelSmallGhostButtonLabel(text: String(localized: "選照片"), systemName: "photo")
                        // 按鈕永遠一行（en「Add Photos」不折成兩行）
                        .fixedSize()
                }
                // 按鈕先拿到自己的寬度，左側標題／說明再依剩餘寬度自然換行、
                // 不會把按鈕擠爆。
                .layoutPriority(1)
                .disabled(isImporting || isSaving || isAtPhotoCap)
                // B／C 的停用外觀在按鈕面裡（實色淡底＋次要字），不再疊半透明（§5.2）。
                .opacity((isImporting || isSaving || isAtPhotoCap) && !isStyled ? 0.5 : 1)
                .accessibilityLabel(String(localized: "選照片"))
            }
            if !places.isEmpty && !isImporting {
                // 「點列展開照片」的 affordance 只有 10pt 小箭頭，補一行指路。
                Text("點地點可以看照片、拿掉不要的。")
                    .parentFont(.doodleHandwrite(12))
                    .parentInkSoft()
                    .padding(.top, 2)
            }
            if isAtPhotoCap {
                // 軟上限：正向口吻，不做進度／百分比。
                Text("這趟已經很豐富了！一趟最多 \(TravelTrip.maxPhotosPerTrip) 張照片。")
                    .parentFont(.doodleHandwrite(13))
                    .parentInkSoft()
                    .padding(.top, 2)
            }
            if skippedCount > 0 && !isImporting {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.circle")
                        .font(.system(size: 12, weight: .bold))
                        .accessibilityHidden(true)
                    Text("\(skippedCount) 張照片讀不到，確認已從 iCloud 下載後可以再選一次。")
                        .parentFont(.doodleHandwrite(13))
                }
                .parentInkSoft()
                .padding(.top, 2)
                .accessibilityElement(children: .combine)
            }
            if showsNeedsPlaceHint {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "mappin.circle")
                        .font(.system(size: 12, weight: .bold))
                        .accessibilityHidden(true)
                    // 正向口吻、直接指路：下方若還有沒位置的照片，就請家長幫它們選地點。
                    Text(unlocated.isEmpty
                         ? String(localized: "再選幾張有位置的照片吧")
                         : String(localized: "再選幾張有位置的照片，或幫下面的照片選個地點"))
                        .parentFont(.doodleHandwrite(13))
                }
                .parentInkSoft()
                .padding(.top, 2)
                .accessibilityElement(children: .combine)
            }
            if isImporting {
                importingRow
            } else if !places.isEmpty {
                VStack(spacing: 0) {
                    ForEach(places) { place in
                        placeRow(place)
                        if expandedPlaceIDs.contains(place.id) {
                            draftPhotoStrip(place)
                        }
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
        .doodleShadowOffsetPadding()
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
                if geocodeTotal > 0 {
                    Text("正在找第 \(geocodeCurrent)／\(geocodeTotal) 個地方的名字…")
                        .parentFont(.doodleHandwrite(13))
                        .parentInkSoft()
                } else if progressTotal > 0 {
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
        let expanded = expandedPlaceIDs.contains(place.id)
        return HStack(spacing: 12) {
            // 縮圖＝展開／收起鈕（44pt）；VoiceOver 另掛「移除這個地點」動作。
            Button {
                toggleExpanded(place)
            } label: {
                placeThumbnail(place)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // 帶地名：三個地點列讀起來才分得出是哪一個，「移除這個地點」也才有明確對象。
            .accessibilityLabel(
                expanded
                    ? String(localized: "收起 \(place.name) 的照片")
                    : String(localized: "顯示 \(place.name) 的照片")
            )
            .accessibilityAction(named: Text("移除這個地點")) { pendingDraftPlaceRemoval = place }
            // 長按縮圖「移除這個地點」——掛在整列會蓋到地名欄，長按地名會先跳系統文字選單。
            .contextMenu {
                Button(role: .destructive) {
                    pendingDraftPlaceRemoval = place
                } label: {
                    Label("移除這個地點", systemImage: "trash")
                }
            }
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
                HStack(spacing: 4) {
                    Text("\(dateText(place.visitedAt))・\(place.photos.count) 張照片")
                        .parentFont(.doodleHandwrite(13))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .heavy))
                        .rotationEffect(.degrees(expanded ? 180 : 0))
                        .animation(.easeOut(duration: 0.18), value: expanded)
                        .accessibilityHidden(true)
                }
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
        .contentShape(Rectangle())
        // 點列（地名欄與換地點鈕以外的地方）展開／收起照片。
        .onTapGesture { toggleExpanded(place) }
    }

    /// 地點列縮圖：第一張照片（移除後自動換成下一張）；還沒產生就先放回憶章。
    @ViewBuilder
    private func placeThumbnail(_ place: TravelDraftPlace) -> some View {
        if let first = place.photos.first, let image = thumbnails[first.id] {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: 44, height: 44)
                .modifier(DoodlePhotoFrame(
                    shape: RoundedRectangle(cornerRadius: 10, style: .continuous),
                    legacyLineWidth: 2,
                    classicStroke: .clearColor
                ))
        } else {
            TravelStampView(name: place.name, dateText: nil, size: 44)
        }
    }

    /// 展開的照片縮圖列（44pt、可換行）＋「移除這個地點」。
    private func draftPhotoStrip(_ place: TravelDraftPlace) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            draftPhotoFlow(place.photos)
            Button {
                pendingDraftPlaceRemoval = place
            } label: {
                DoodlePill(label: String(localized: "移除這個地點"), icon: "trash", fill: theme.red)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "移除這個地點"))
        }
        .padding(.leading, 56)
        .padding(.bottom, 10)
    }

    /// 草稿照片縮圖（44pt）換行排列，每張右上角一顆 ink 邊圓形「×」（觸控區 44pt）。
    /// 間距 16／上緣留 10：相鄰「×」的 44pt 命中區不重疊、也不蓋到上一列。
    private func draftPhotoFlow(_ photos: [TravelDraftPhoto]) -> some View {
        TravelFlowLayout(spacing: 16) {
            ForEach(Array(photos.enumerated()), id: \.element.id) { index, photo in
                draftPhotoCell(photo, index: index)
            }
        }
        .padding(.top, 10)
        .padding(.trailing, 8)
    }

    private func draftPhotoCell(_ photo: TravelDraftPhoto, index: Int) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let classic = parentStyle == .classic
        return ZStack(alignment: .topTrailing) {
            Group {
                if let image = thumbnails[photo.id] {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Rectangle().fill(theme.pink)
                }
            }
            .frame(width: 44, height: 44)
            .modifier(DoodlePhotoFrame(shape: shape, legacyLineWidth: 2, classicStroke: .clearColor))
            .accessibilityHidden(true)
            Button {
                removeDraftPhoto(id: photo.id)
            } label: {
                if isStyled {
                    // 1.17 B／C：白圓「×」（B 小柔影、C 細邊）；視覺 22pt、命中 44pt。
                    StyleCircleFace(systemName: "xmark", diameter: 22, iconSize: 10)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                } else {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .heavy))
                        .foregroundStyle(classic ? Color.white : theme.ink)
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(classic ? Color.appDanger : theme.paper))
                        .overlay(Circle().stroke(classic ? Color.clear : theme.ink, lineWidth: 2))
                        // 視覺 22pt、命中 44pt；圓心落在縮圖右上角內縮 4pt。
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
            }
            .buttonStyle(.plain)
            .offset(x: 14, y: -14)
            .accessibilityLabel(String(localized: "移除第 \(index + 1) 張照片"))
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

    /// 「7月21日」（zh-Hant／ja）、「Jul 21」（en）——與旅程詳情地點列同一支 helper。
    private func dateText(_ date: Date) -> String {
        TravelText.monthDay(date)
    }

    // MARK: 沒有位置的照片（orange banner）

    private var unlocatedBanner: some View {
        VStack(alignment: .leading, spacing: 0) {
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
            // 不想留的照片可以逐張拿掉（× 在 Button 外面，不跟整卡的點擊打架）。
            draftPhotoFlow(unlocated)
                .padding(.horizontal, 14)
                .padding(.bottom, 14)
        }
        .doodleCardStyle(background: theme.orange, classicBackground: theme.orange.opacity(0.45))
        .doodleShadowOffsetPadding()
    }

    // MARK: 匯入

    private func startImport(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty, !isImporting else { return }
        isImporting = true
        progressCurrent = 0
        progressTotal = items.count
        geocodeCurrent = 0
        geocodeTotal = 0
        let sources: [any TravelPhotoSource] = items.map { TravelPickerPhotoSource($0) }
        Task {
            let service = TravelImportService()
            let result = await service.importPhotos(sources, progress: { current, total in
                progressCurrent = current
                progressTotal = total
            }, geocodeProgress: { current, total in
                geocodeCurrent = current
                geocodeTotal = total
            })
            merge(result)
            pickerItems = []
            isImporting = false
            geocodeTotal = 0
        }
    }

    private func merge(_ result: TravelImportResult) {
        places.append(contentsOf: result.places)
        unlocated.append(contentsOf: result.unlocated)
        skippedCount += result.skipped
        if !result.places.isEmpty || !result.unlocated.isEmpty { hasImported = true }
        ensureThumbnails(for: result.places.compactMap { $0.photos.first })
        ensureThumbnails(for: result.unlocated)
        autoFillDates()
    }

    // MARK: 草稿移除（純函數 TravelDraftEditing，UI 只負責指派回來與縮圖收尾）

    private func toggleExpanded(_ place: TravelDraftPlace) {
        if expandedPlaceIDs.contains(place.id) {
            expandedPlaceIDs.remove(place.id)
        } else {
            expandedPlaceIDs.insert(place.id)
            ensureThumbnails(for: place.photos)
        }
    }

    /// 移除一張草稿照片（地點內或沒位置列）。地點只剩這一張時不直接拿掉——依
    /// TravelDraftEditing 規則整個地點會跟著消失，所以改走「移除這個地點？」確認，
    /// 與其他刪地點入口一致，不會一指誤觸「×」整列就無聲不見。
    private func removeDraftPhoto(id: UUID) {
        if let place = places.first(where: { $0.photos.contains { $0.id == id } }), place.photos.count == 1 {
            pendingDraftPlaceRemoval = place
            return
        }
        applyDraft(TravelDraftEditing.removePhoto(id: id, from: draftResult))
        thumbnails[id] = nil
    }

    /// 移除一個草稿地點（連同照片；confirmationDialog 已確認）。
    private func removeDraftPlace(id: UUID) {
        let victimPhotoIDs = places.first { $0.id == id }?.photos.map(\.id) ?? []
        applyDraft(TravelDraftEditing.removePlace(id: id, from: draftResult))
        for photoID in victimPhotoIDs { thumbnails[photoID] = nil }
    }

    /// 把純函數的結果指派回 @State；收掉已不存在的展開列、補第一張縮圖
    /// （被移除的若是第一張，列縮圖要換成下一張）。
    private func applyDraft(_ result: TravelImportResult) {
        places = result.places
        unlocated = result.unlocated
        expandedPlaceIDs = expandedPlaceIDs.filter { id in places.contains { $0.id == id } }
        ensureThumbnails(for: places.compactMap { $0.photos.first })
    }

    /// 還沒有縮圖的照片才產生（避免展開／合併時重做）。
    private func ensureThumbnails(for photos: [TravelDraftPhoto]) {
        for photo in photos where thumbnails[photo.id] == nil {
            loadThumbnail(key: photo.id, data: photo.compressed)
        }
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
            // 產生期間這張可能已被移除：不回填，免得字典留著孤兒。
            guard let image, stillHasDraftPhoto(id: key) else { return }
            thumbnails[key] = image
        }
    }

    private func stillHasDraftPhoto(id: UUID) -> Bool {
        unlocated.contains { $0.id == id } || places.contains { place in place.photos.contains { $0.id == id } }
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
            guard let first = places.first(where: { $0.id == id })?.photos.first else { return [] }
            return thumbnails[first.id].map { [$0] } ?? []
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
            unlocated = []
            autoFillDates()
        }
    }

    // MARK: 儲存

    /// 儲存入口：還有沒位置的照片時先問一次（它們不會被寫入）。
    private func save() {
        guard canSave else { return }
        if !unlocated.isEmpty {
            showSkipUnlocatedConfirm = true
            return
        }
        performSave()
    }

    /// 旅行本體（標題／日期／參加者）在主 context 存好 → 地點＋照片交給
    /// TravelTripSaver 背景寫入 → 成功才 onSaved()＋dismiss。任一步失敗：
    /// rollback 主 context（新旅行也一併撤掉），顯示「儲存失敗」，草稿留著可重試。
    private func performSave() {
        guard canSave else { return }
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: startDate)
        let end = max(start, calendar.startOfDay(for: endDate))
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = trimmedTitle.isEmpty ? defaultTitle : trimmedTitle
        let participantIDs = children.map(\.id).filter { selectedKidIds.contains($0) }

        let target: TravelTrip
        let isNewTrip: Bool
        if let trip {
            target = trip
            isNewTrip = false
            var changed = false
            if trip.title != resolvedTitle { trip.title = resolvedTitle; changed = true }
            if trip.startDate != start { trip.startDate = start; changed = true }
            if trip.endDate != end { trip.endDate = end; changed = true }
            trip.setParticipants(participantIDs)
            // 舊資料沒掛家庭的話順手補上（值拷貝，不算內容變動、不 bump updatedAt）。
            if trip.familyId == nil, let familyId { trip.familyId = familyId }
            if changed { trip.updatedAt = Date() }
        } else {
            target = TravelTrip(
                familyId: familyId,
                title: resolvedTitle,
                startDate: start,
                endDate: end,
                participantIds: participantIDs
            )
            isNewTrip = true
            modelContext.insert(target)
        }

        do {
            try modelContext.save()
        } catch {
            // 已 insert 的新旅行還留在 mainContext 當 pending insert，撤掉免得重試時重複。
            modelContext.rollback()
            showSaveError = true
            return
        }

        let drafts = places
        guard !drafts.isEmpty else {
            // 1.16：只改旅行本體（標題／日期／參加者）也要推；有地點的那條由
            // TravelTripSaver 存檔成功後觸發。
            TravelShareEngine.poke(.localChange)
            onSaved()
            dismiss()
            return
        }

        isSaving = true
        let tripID = target.id
        let saver = TravelTripSaver(modelContainer: modelContext.container)
        Task {
            do {
                _ = try await saver.save(tripID: tripID, drafts: drafts)
                // 壓縮 Data 立刻釋放（SwiftData 那份已落地）。
                places = []
                unlocated = []
                thumbnails = [:]
                isSaving = false
                onSaved()
                dismiss()
            } catch {
                if isNewTrip {
                    // 旅行本體已存進去但地點沒寫成：撤掉空旅行，讓重試時再建。
                    // WP3：走 removeTrip（記進本機刪除清單）——中間若有一輪共享同步已把空旅行
                    // 推上去，也會跟著從共享區域刪掉，不會被當成遺失又拉回來。
                    _ = try? TravelPhotoRemoval.removeTrip(id: target.id, in: modelContext)
                }
                isSaving = false
                showSaveError = true
            }
        }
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
    /// 1.17 第 5 批：B／C＝小型 ghost 鈕（B 白底＋藍柔影、C 暖灰＋1.5pt 邊，§3 `.ghost`），
    /// 停用時實色淡底＋次要字（不再由呼叫端疊 50% 半透明）。
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        if parentStyle != .classic && visualStyle != .classic {
            let candy = visualStyle == .candy
            let shape = RoundedRectangle(cornerRadius: tokens.tileRadius, style: .continuous)
            let fill: Color = isEnabled
                ? (candy ? tokens.surface : tokens.warmGray)
                : (candy ? tokens.divider : tokens.warmGray)
            HStack(spacing: 6) {
                if let systemName {
                    Image(systemName: systemName).font(.system(size: 15, weight: .bold))
                }
                Text(text)
                    .font(.styleTitle(candy ? 16 : 15))
            }
            .foregroundStyle(isEnabled ? tokens.ink : tokens.inkSoft)
            .padding(.horizontal, 16)
            .frame(minHeight: 44)
            .background(
                shape
                    .fill(fill)
                    .shadow(color: candy && isEnabled ? tokens.cardShadowColor : .clear, radius: 6, x: 0, y: 4)
            )
            .overlay(shape.strokeBorder(candy ? Color.clear : tokens.cardBorder, lineWidth: 1.5))
        } else if parentStyle == .classic {
            HStack(spacing: 6) {
                if let systemName {
                    Image(systemName: systemName).font(.system(size: 14, weight: .semibold))
                }
                Text(text)
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(theme.primaryText)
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
        let schema = ModelStoreLayout.fullSchema()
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
        return TravelTripFormSheet(
            familyId: family.id,
            children: TravelTripFormSheet.children(from: [jie, pei]),
            demoImport: demo,
            onSaved: {}
        )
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
