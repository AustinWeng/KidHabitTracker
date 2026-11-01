import SwiftUI
import SwiftData
import MapKit

/// 1.15 旅行回憶：旅程詳情（TripDetail artboard）。
/// 摘要卡（日期＋「當時」年齡貼紙）、局部地圖卡 180pt（固定顯示該旅程地點，
/// 小尺寸圖釘）、依日期排的地點列（小回憶章＋地名＋行政區・日期＋照片列＋
/// 一句話回憶）；點地點 → 地點卡；左滑刪地點；照片列縮圖長按／VoiceOver 動作
/// 「移除這張照片」；toolbar plus → 把照片加進這趟旅行；
/// 底部 danger 按鈕「刪除這趟旅行」（confirmationDialog）。
/// 移除照片／刪地點走 TravelPhotoRemoval（與地點卡共用：封面重算、updatedAt、縮圖快取）。
struct TravelTripDetailView: View {
    let trip: TravelTrip

    @Environment(\.modelContext) private var modelContext
    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var parentStyle
    /// 1.17 第 5 批：B／C 的卡片列拿掉硬陰影補位（見 doodleSection）。
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.dismiss) private var dismiss
    @Query private var families: [Family]
    @Query private var allProfiles: [UserProfile]

    @State private var selectedPlace: TravelPlace?
    @State private var showAddSheet = false
    @State private var showDeleteTripConfirm = false
    /// 照片列縮圖長按／VoiceOver 選了「移除這張照片」→ 先問一次。
    @State private var pendingPhotoRemoval: TravelPhoto?
    /// TravelPhotoRemoval save 失敗（已 rollback）→ alert「移除失敗」。
    @State private var showRemovalError = false
    /// 刪除旅行後 model 物件已失效——body 不再碰 trip，立刻 dismiss。
    @State private var isDeleted = false

    private var places: [TravelPlace] { trip.sortedPlaces }

    private var locatedPlaces: [TravelPlace] { places.filter(\.hasCoordinate) }

    /// 「當時」貼紙：每個參加的孩子一顆（有生日才有）。
    private var ageLabels: [String] {
        trip.participantProfiles(from: allProfiles).compactMap {
            TravelAgeLabel.text(name: $0.name, birthDate: $0.birthDate, at: trip.startDate)
        }
    }

    var body: some View {
        Group {
            if isDeleted {
                Color.clear
                    .background { DoodlePaperBackground() }
                    .navigationBarBackButtonHidden(true)
            } else {
                content
            }
        }
        // 1.16：另一位家長刪了這趟旅行，引擎在背景 ModelActor 套用後主 context 的 trip
        // 失效但 isDeleted 不會變 true——用引擎發佈的 id 把畫面關掉。
        .onChange(of: TravelShareStatus.shared.remoteDeletedIDs) { _, deleted in
            guard !isDeleted, deleted.contains(tripID) else { return }
            isDeleted = true
            dismiss()
        }
    }

    /// 進頁時記下的 id（值拷貝，之後不再碰 trip 也能比對）。
    private var tripID: UUID { trip.id }

    private var content: some View {
        List {
            doodleSection { summaryCard }
            if !locatedPlaces.isEmpty {
                doodleSection { mapCard }
            }
            placesSection
            doodleSection { deleteTripButton }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background { DoodlePaperBackground() }
        .navigationTitle(trip.title)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .parentToolbarBackground()
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                DoodleNavCircleButton(systemName: "chevron.left", accessibility: String(localized: "返回")) {
                    dismiss()
                }
            }
            ToolbarItem(placement: .principal) {
                Text(trip.title)
                    .parentFont(.doodleTitle(20))
                    .parentInk()
                    .lineLimit(1)
            }
            ToolbarItem(placement: .primaryAction) {
                DoodleNavCircleButton(systemName: "plus", accessibility: String(localized: "加照片")) {
                    showAddSheet = true
                }
            }
        }
        .sheet(isPresented: $showAddSheet) {
            // 1.16 PR1：旅行沒有 family 關係了，只帶 familyId（值拷貝）與小孩清單。
            TravelTripFormSheet(
                familyId: trip.familyId ?? families.primary?.id,
                children: TravelTripFormSheet.children(from: families.primary?.profiles ?? []),
                trip: trip,
                onSaved: {}
            )
        }
        .sheet(item: $selectedPlace) { place in
            TravelPlaceCardView(place: place)
        }
        .confirmationDialog(
            "刪除這趟旅行？",
            isPresented: $showDeleteTripConfirm,
            titleVisibility: .visible
        ) {
            Button("刪除", role: .destructive) { deleteTrip() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("旅行裡的地點、照片與回憶章會一起移除。")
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
        .alert("移除失敗", isPresented: $showRemovalError) {
            Button("好", role: .cancel) {}
        } message: {
            Text("儲存資料時發生錯誤，請重試。")
        }
    }

    // MARK: Doodle scaffolding（同 GrowthTrackingView）

    @ViewBuilder
    private func doodleSection<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        if parentStyle == .classic {
            Section { content() }
        } else if !visualStyle.isLegacyLook {
            // 1.17 B／C：柔影不佔版面，不再補右 3／下 5；List 會把超出列高的柔影切成
            // 直線，交給 doodleListRow（同成長頁）。
            Section {
                content()
                    .doodleListRow(vertical: 4, horizontal: 20)
            }
        } else {
            Section {
                content()
                    .padding(.trailing, DoodleTokens.shadowOffset.width)
                    .padding(.bottom, DoodleTokens.shadowOffset.height)
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 4, trailing: 20))
        }
    }

    // MARK: ① 摘要卡

    private var summaryCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "calendar")
                    .font(.system(size: 14, weight: .bold))
                    .parentInkSoft()
                Text(TravelText.dateRange(trip.startDate, trip.endDate))
                    .parentFont(.doodleBody(13))
                    .parentInkSoft()
            }
            if !ageLabels.isEmpty {
                // 貼紙走可換行的 flow layout：en／ja 的「Alex 8 years 1 month」
                //「ひなた 4さい5か月」比 zh 寬，第二顆放不下就落到下一行，和第一顆
                // 對齊；不再用橫向 ScrollView（第二顆貼著卡片內緣被切一半、又沒有
                // 任何可捲動提示，看起來像破版）。
                HStack(alignment: .top, spacing: 10) {
                    Text("當時")
                        .parentFont(.doodleBody(12))
                        .parentInkSoft()
                        .fixedSize()
                        // 貼紙約 26pt 高、標籤約 15pt：往下 5pt 對齊第一行貼紙中線
                        .padding(.top, 5)
                    TravelFlowLayout(spacing: 10) {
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
                }
                .padding(.vertical, 2)
                .padding(.leading, 2)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle(background: theme.cream)
    }

    // MARK: ② 局部地圖卡（180pt，不可互動）

    private var mapCard: some View {
        let radius: CGFloat = parentStyle == .classic ? 12 : DoodleTokens.cardRadius
        var region = TravelMapGeometry.region(
            fitting: locatedPlaces.compactMap(\.coordinate),
            paddingFraction: 0.35,
            minimumSpan: 0.3
        )
        // 地區貼紙走 safeAreaInset 後，MapKit 只把 region 塞進貼紙上方的安全區
        //（約 126pt）：緯度跨度放大 30%、中心往北偏 15%，最北的圖釘（面在點的
        // 上方約 40pt）才不會被上緣切掉（同 TravelMiniMapView 的留頭做法）。
        region.span.latitudeDelta = min(region.span.latitudeDelta * 1.3, 170)
        region.center.latitude = min(region.center.latitude + region.span.latitudeDelta * 0.15, 80)
        // 地區貼紙走 safeAreaInset（不是 ZStack 疊上去）：MapKit 會把 Apple 標誌
        // 與法律資訊上移到貼紙之上，不被遮住；地圖仍畫滿 180pt。
        return Map(initialPosition: .region(region), interactionModes: []) {
            if parentStyle == .classic {
                ForEach(locatedPlaces, id: \.id) { place in
                    if let coordinate = place.coordinate {
                        Marker(place.name, coordinate: coordinate)
                            .tint(theme.primary)
                    }
                }
            } else {
                ForEach(locatedPlaces, id: \.id) { place in
                    if let coordinate = place.coordinate {
                        Annotation(coordinate: coordinate, anchor: .bottom) {
                            TravelPlacePin(place: place, scale: 0.75)
                        } label: {
                            EmptyView()
                        }
                    }
                }
            }
        }
        .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll, showsTraffic: false))
        .mapControlVisibility(.hidden)
        .allowsHitTesting(false)
        .safeAreaInset(edge: .bottom, alignment: .leading) {
            DoodleStickerChip(
                text: regionSticker,
                fill: theme.paper,
                textColor: theme.inkSoft,
                tilt: -1.2,
                font: .doodleHandwrite(13)
            )
            .padding(12)
        }
        .frame(height: 180)
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .doodleCardStyle(background: theme.cream, cornerRadius: radius)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(regionSticker)
    }

    /// 「沖繩縣・3 個地方」：最多地點所在的一級行政區＋地點數。
    private var regionSticker: String {
        if let area = TravelText.dominantAdminArea(in: places) {
            return String(localized: "\(area)・\(places.count) 個地方")
        }
        return String(localized: "\(places.count) 個地方")
    }

    // MARK: ③ 地點列

    private var placesSection: some View {
        Section {
            if places.isEmpty {
                // 地點全刪光旅程仍保留：提示還沒有地點（右上 plus 可再加照片）。
                emptyPlacesRow
            }
            ForEach(places, id: \.id) { place in
                let rowPhotos = Array(place.sortedPhotos.prefix(TravelPlaceRow.maxPhotos))
                // 整列不包成 Button：Button label 裡的子 view 掛 .contextMenu 會被
                // 按鈕的觸控攔截、長按不彈（照片列「移除這張照片」就靠這條）。改用
                // onTapGesture 開地點卡；縮圖的 contextMenu 是獨立的 UIKit 互動，
                // 長按與點列互不干擾。
                TravelPlaceRow(place: place, photos: rowPhotos) { photo in
                    pendingPhotoRemoval = photo
                }
                .padding(parentStyle == .classic ? 0 : 16)
                .doodleCardStyle(background: theme.paper)
                .contentShape(Rectangle())
                .onTapGesture { selectedPlace = place }
                // VoiceOver：整列合成一個按鈕元素（點一下開地點卡）；照片列本身
                // accessibilityHidden，逐張移除用自訂動作。
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityHint(String(localized: "開啟地點卡"))
                .accessibilityAction { selectedPlace = place }
                .accessibilityActions {
                    ForEach(Array(rowPhotos.enumerated()), id: \.element.id) { index, photo in
                        Button(String(localized: "移除第 \(index + 1) 張照片")) {
                            pendingPhotoRemoval = photo
                        }
                    }
                }
                .doodleListRow(vertical: 6)
            }
            .onDelete { offsets in
                deletePlaces(at: offsets)
            }
        }
    }

    private var emptyPlacesRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("還沒有地點")
                .parentFont(.doodleHandwrite(16))
                .parentInk()
            Text("點右上角的＋，把照片加進這趟旅行。")
                .parentFont(.doodleBody(13))
                .parentInkSoft()
        }
        .padding(parentStyle == .classic ? 0 : 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle(background: theme.paper)
        .doodleListRow(vertical: 6)
        .accessibilityElement(children: .combine)
    }

    // MARK: ④ 刪除旅行

    private var deleteTripButton: some View {
        Button(role: .destructive) {
            showDeleteTripConfirm = true
        } label: {
            Label("刪除這趟旅行", systemImage: "trash")
                .parentFont(.doodleHandwrite(17))
        }
        .buttonStyle(.doodle(.danger, fullWidth: true))
        .padding(.top, 6)
    }

    // MARK: Actions

    /// 左滑刪地點：封面重算、updatedAt、縮圖快取都在 TravelPhotoRemoval；
    /// 刪到最後一個地點旅程仍保留。多個 offset（日後 EditMode 多選）一次 delete、
    /// 單次 save——要嘛全成功、要嘛全 rollback，不會半刪。
    private func deletePlaces(at offsets: IndexSet) {
        let current = places
        let victims = offsets.compactMap { current.indices.contains($0) ? current[$0] : nil }
        guard !victims.isEmpty else { return }
        do {
            try TravelPhotoRemoval.removePlaces(victims, in: modelContext)
        } catch {
            showRemovalError = true
        }
    }

    private func removePhoto(_ photo: TravelPhoto) {
        do {
            try TravelPhotoRemoval.removePhoto(photo, in: modelContext)
        } catch {
            showRemovalError = true
        }
    }

    private func deleteTrip() {
        isDeleted = true
        // 已被另一位家長刪掉（主 context 物件失效）→ 不再 delete，直接關頁。
        guard TravelPhotoRemoval.tripExists(tripID, in: modelContext) else {
            dismiss()
            return
        }
        // WP3：走 TravelPhotoRemoval.removeTrip——存檔成功後記進本機刪除清單，家庭共享引擎
        // 才會把這趟旅行（連同地點與照片）從共享區域刪掉；它也負責排一輪同步。
        _ = try? TravelPhotoRemoval.removeTrip(id: tripID, in: modelContext)
        dismiss()
    }
}

// MARK: - 地點列

/// 小回憶章（只放地名）＋地名＋「行政區・M月d日」＋照片列（56pt，長按可移除）＋一句話回憶。
private struct TravelPlaceRow: View {
    /// 照片列最多幾張（其餘在地點卡看）。
    static let maxPhotos = 5

    let place: TravelPlace
    /// 呼叫端已依 sortedPhotos 取前 maxPhotos 張（同時餵 VoiceOver 動作）。
    let photos: [TravelPhoto]
    /// 縮圖長按「移除這張照片」（呼叫端負責 confirmationDialog）。
    var onRemovePhoto: (TravelPhoto) -> Void

    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var parentStyle

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                // 設計稿：小章只放地名、aria-hidden——地名／日期由右側文字唸，不重複。
                TravelStampView(name: place.name, dateText: nil, size: 56)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(place.name)
                        .parentFont(.doodleHandwrite(16))
                        .parentInk()
                        .lineLimit(1)
                    Text("\(TravelText.regionLine(for: place))・\(TravelText.monthDay(place.visitedAt))")
                        .parentFont(.doodleBody(13))
                        .parentInkSoft()
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
                    .parentInkSoft(0.7)
            }
            if !photos.isEmpty {
                HStack(spacing: 8) {
                    ForEach(photos, id: \.id) { photo in
                        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
                        TravelPhotoThumbnail(photoID: photo.id, updatedAt: photo.updatedAt, imageFetchedAt: photo.imageFetchedAt)
                            .frame(width: 56, height: 56)
                            .modifier(DoodlePhotoFrame(shape: shape, legacyLineWidth: 2))
                            .contentShape(shape)
                            .contextMenu {
                                Button(role: .destructive) {
                                    onRemovePhoto(photo)
                                } label: {
                                    Label("移除這張照片", systemImage: "trash")
                                }
                            }
                    }
                }
                .accessibilityHidden(true)
            }
            if !place.quote.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("一句話回憶")
                        .parentFont(.doodleBody(12))
                        .parentInkSoft()
                        .fixedSize()
                    Text("“\(place.quote)”")
                        .parentFont(.doodleHandwrite(16))
                        .parentInk()
                        .lineLimit(2)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}
