import SwiftUI
import MapKit
import CoreLocation

// MARK: - 旅行回憶：手動選地點（sheet，1.15）
//
// 兩條路：
//   1. 搜尋框（MKLocalSearchCompleter，景點＋地址）→ 點結果 → MKLocalSearch 解析
//      成座標與行政區 → onPick。
//   2. 「在地圖上選」→ 展開 180pt 地圖卡，點一下放圖釘 → 反向地理編碼
//      （TravelGeocoder.shared，與匯入同口徑）→「用這個位置」→ onPick。
// 呼叫端（新增旅行 sheet 的「換地點」／「沒有位置的照片」、地點卡）拿到
// TravelPickedPlace 自行回填；本 sheet 在 onPick 後自行 dismiss。

/// 使用者選定的地點（值型別，跨 sheet 傳遞）。
struct TravelPickedPlace: Sendable, Equatable {
    var name: String
    var countryCode: String
    var adminArea: String
    var locality: String
    var latitude: Double
    var longitude: Double
}

enum TravelPickPlaceError: Error {
    case noResult
}

// MARK: - 搜尋模型

/// MKLocalSearchCompleter 的 SwiftUI 包裝。delegate 回呼慣例在主執行緒，
/// 但文件沒有明文保證、protocol 也沒標 MainActor：用 nonisolated 接、
/// `Task { @MainActor in }` 跳回來（不用 assumeIsolated，背景回呼也不會 crash）。
@MainActor
@Observable
final class TravelPlaceSearchModel: NSObject, MKLocalSearchCompleterDelegate {

    struct Suggestion: Identifiable {
        let id: Int
        let title: String
        let subtitle: String
        let completion: MKLocalSearchCompletion
    }

    private(set) var suggestions: [Suggestion] = []
    private(set) var failed = false

    private let completer = MKLocalSearchCompleter()

    override init() {
        super.init()
        completer.resultTypes = [.pointOfInterest, .address]
        completer.delegate = self
    }

    func update(query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        failed = false
        guard !trimmed.isEmpty else {
            completer.cancel()
            suggestions = []
            return
        }
        completer.queryFragment = trimmed
    }

    /// 搜尋偏好區域（這趟旅行其他地點的 bounding region）：「國際通」優先出
    /// 沖繩的景點，而不是桃園／台北的「國際通商」公司。
    func setRegion(_ region: MKCoordinateRegion?) {
        if let region { completer.region = region }
    }

    /// MKLocalSearchCompletion 不是 Sendable，用 @unchecked Sendable 盒子把
    /// 結果從 delegate 回呼帶進 MainActor Task（結果物件只在主執行緒被讀）。
    private struct ResultsBox: @unchecked Sendable {
        let results: [MKLocalSearchCompletion]
    }

    nonisolated func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        let box = ResultsBox(results: completer.results)
        Task { @MainActor in
            self.suggestions = box.results.enumerated().map { index, item in
                Suggestion(id: index, title: item.title, subtitle: item.subtitle, completion: item)
            }
            self.failed = false
        }
    }

    nonisolated func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        // 查詢被新字串取代時 MapKit 也會回一次錯（cancelled）：只在還是同一個
        // 字串、且不是取消時才顯示「現在找不到地點」，輸入中不會閃訊息。
        let fragment = completer.queryFragment
        let nsError = error as NSError
        let cancelled = nsError.code == NSUserCancelledError
            || (nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled)
        Task { @MainActor in
            guard !cancelled, self.completer.queryFragment == fragment else { return }
            self.suggestions = []
            self.failed = true
        }
    }

    /// 一筆建議 → MKLocalSearch → 第一個 MKMapItem → 值型別。
    ///
    /// `MKMapItem.placemark` 自 iOS 26 起標 deprecated（改用 location／
    /// addressRepresentations），但 deployment target 是 17，`location` 17–25
    /// 不存在、`addressRepresentations` 又拿不到一級行政區；照 TravelGeocoder
    /// 的取捨沿用 placemark，等 iOS 26 成為最低版本再換。
    func resolve(_ suggestion: Suggestion) async throws -> TravelPickedPlace {
        let request = MKLocalSearch.Request(completion: suggestion.completion)
        let search = MKLocalSearch(request: request)
        let fallbackName = suggestion.title
        return try await withCheckedThrowingContinuation { continuation in
            search.start { response, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                guard let item = response?.mapItems.first else {
                    continuation.resume(throwing: TravelPickPlaceError.noResult)
                    return
                }
                let placemark = item.placemark
                let name = (item.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                continuation.resume(returning: TravelPickedPlace(
                    name: name.isEmpty ? fallbackName : name,
                    countryCode: TravelPlace.normalizeCountryCode(placemark.isoCountryCode ?? ""),
                    adminArea: placemark.administrativeArea ?? "",
                    locality: placemark.locality ?? placemark.subAdministrativeArea ?? "",
                    latitude: placemark.coordinate.latitude,
                    longitude: placemark.coordinate.longitude
                ))
            }
        }
    }
}

// MARK: - Sheet

struct TravelPickPlaceSheet: View {
    let initialQuery: String
    /// 呼叫端可帶「這幾張照片會放在這個地點」的縮圖（可空）。
    var contextThumbnails: [UIImage]
    /// 搜尋偏好區域＋地圖初始視野（這趟旅行其他有座標地點的 bounding region）；
    /// nil = 沒有線索，用 defaultRegion。
    var searchRegion: MKCoordinateRegion?
    var onPick: (TravelPickedPlace) -> Void

    init(initialQuery: String = "",
         contextThumbnails: [UIImage] = [],
         searchRegion: MKCoordinateRegion? = nil,
         onPick: @escaping (TravelPickedPlace) -> Void) {
        self.initialQuery = initialQuery
        self.contextThumbnails = contextThumbnails
        self.searchRegion = searchRegion
        self.onPick = onPick
        _query = State(initialValue: initialQuery)
        _cameraPosition = State(initialValue: .region(searchRegion ?? TravelPickPlaceSheet.defaultRegion))
        #if DEBUG
        _showMap = State(initialValue: TravelPickPlaceSheet.debugShowsMapInitially)
        #endif
    }

    #if DEBUG
    /// Preview／截圖用：一開就展開地圖卡（正式流程由「在地圖上選」列切換）。
    @MainActor static var debugShowsMapInitially = false
    #endif

    @Environment(\.dismiss) private var dismiss
    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var parentStyle
    /// 1.17 第 5 批：B／C 的圖釘、縮圖框與卡片補位（§3、§5.2）。
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    @State private var search = TravelPlaceSearchModel()
    @State private var query: String
    @State private var isResolving = false
    @State private var showMap = false
    @State private var cameraPosition: MapCameraPosition
    @State private var pinCoordinate: CLLocationCoordinate2D?
    @State private var pinInfo: TravelPlaceInfo?
    @State private var isGeocodingPin = false
    @State private var geocodeTask: Task<Void, Never>?
    @State private var showError = false
    @FocusState private var searchFocused: Bool

    /// 沒有任何線索時的初始視野：台灣＋沖繩＋九州一帶。
    static let defaultRegion = MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: 25.5, longitude: 124.5),
        span: MKCoordinateSpan(latitudeDelta: 14, longitudeDelta: 14)
    )

    var body: some View {
        NavigationStack {
            ZStack {
                DoodlePaperBackground()
                ScrollView {
                    VStack(spacing: 14) {
                        searchField
                        if !search.suggestions.isEmpty {
                            resultsCard
                        } else if search.failed {
                            noteCard(String(localized: "現在找不到地點，可以在地圖上選。"))
                        }
                        mapToggleRow
                        if showMap {
                            mapCard
                            confirmPinButton
                        }
                        if !contextThumbnails.isEmpty {
                            contextCard
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 12)
                    .padding(.bottom, 24)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .parentToolbarBackground()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    DoodleNavCircleButton(systemName: "xmark", accessibility: String(localized: "關閉")) {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .principal) {
                    Text("手動選地點")
                        .parentFont(.doodleTitle(20))
                        .parentInk()
                }
            }
            .alert("找不到這個地點", isPresented: $showError) {
                Button("好", role: .cancel) {}
            } message: {
                Text("換個關鍵字試試，或在地圖上選。")
            }
            .onAppear {
                search.setRegion(searchRegion)
                search.update(query: query)
                if query.isEmpty { searchFocused = true }
            }
            .onChange(of: query) { _, newValue in
                search.update(query: newValue)
            }
            .onDisappear {
                geocodeTask?.cancel()
            }
        }
    }

    // MARK: 搜尋框

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 17, weight: .bold))
                .parentInk()
            TextField(String(localized: "搜尋地點"), text: $query)
                .parentFont(.doodleHandwrite(16))
                .parentInk()
                .focused($searchFocused)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .accessibilityLabel(String(localized: "搜尋地點"))
            if !query.isEmpty {
                Button {
                    query = ""
                    searchFocused = true
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .heavy))
                        .foregroundStyle(parentStyle == .classic ? Color(.systemBackground) : theme.paper)
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(parentStyle == .classic ? Color.secondary : theme.inkSoft))
                        // 視覺 20pt、可點 44×44；負邊距吃掉欄位內距，不把欄位撐高。
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.vertical, -10)
                .padding(.trailing, -12)
                .accessibilityLabel(String(localized: "清除搜尋"))
            }
        }
        // 直接放在頁面背景上（沒有外層卡）：B 改白底輸入框（見 doodleFieldBox）。
        .doodleFieldBox(fill: theme.cream, onPage: true)
    }

    // MARK: 結果列

    private var resultsCard: some View {
        VStack(spacing: 0) {
            ForEach(search.suggestions) { suggestion in
                Button {
                    pick(suggestion)
                } label: {
                    HStack(spacing: 12) {
                        DoodleIconBadge(systemName: "mappin.and.ellipse", tint: theme.ink, fill: theme.creamDeep)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(suggestion.title)
                                .parentFont(.doodleHandwrite(16))
                                .parentInk()
                                .lineLimit(1)
                            if !suggestion.subtitle.isEmpty {
                                Text(suggestion.subtitle)
                                    .parentFont(.doodleHandwrite(13))
                                    .parentInkSoft()
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isResolving)
                if suggestion.id != search.suggestions.last?.id {
                    DoodleDashedLine().padding(.horizontal, 16)
                }
            }
        }
        .doodleCardStyle(background: theme.paper)
        .overlay {
            if isResolving {
                ProgressView().tint(theme.ink)
            }
        }
        .doodleShadowOffsetPadding()
    }

    private func noteCard(_ text: String) -> some View {
        Text(text)
            .parentFont(.doodleHandwrite(14))
            .parentInkSoft()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .doodleCardStyle(background: theme.paper)
            .doodleShadowOffsetPadding()
    }

    // MARK: 在地圖上選

    private var mapToggleRow: some View {
        Button {
            withAnimation(.easeOut(duration: 0.2)) { showMap.toggle() }
            searchFocused = false
        } label: {
            HStack(spacing: 12) {
                DoodleIconBadge(systemName: "map", tint: theme.ink, fill: theme.paper)
                VStack(alignment: .leading, spacing: 2) {
                    Text("在地圖上選")
                        .parentFont(.doodleHandwrite(16))
                        .parentInk()
                    Text("點一下地圖放上圖釘")
                        .parentFont(.doodleHandwrite(13))
                        .parentInkSoft()
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .heavy))
                    .parentInkSoft(0.7)
                    .rotationEffect(.degrees(showMap ? 90 : 0))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .doodleCardStyle(background: theme.cream)
        .doodleShadowOffsetPadding()
        .accessibilityAddTraits(.isButton)
    }

    private var mapCard: some View {
        // iOS 27 SDK：Map／Annotation 的 closure 是 Sendable，先取值再進去。
        let ink = theme.ink
        let pin = pinCoordinate
        let classic = parentStyle == .classic
        // 1.17 第 5 批：B／C 的圖釘（白貼紙邊＋柔影、不旋轉）；nil＝1.16 手繪 A。
        let styledPin: TravelPickPinView.Styled? = (classic || visualStyle.isLegacyLook)
            ? nil
            : TravelPickPinView.Styled(
                face: visualStyle == .candy ? tokens.yellow : tokens.tint,
                icon: visualStyle == .candy ? tokens.ink : tokens.text,
                borderWidth: visualStyle == .candy ? 3 : 2.5
            )
        return MapReader { proxy in
            Map(position: $cameraPosition, interactionModes: [.pan, .zoom]) {
                if let pin {
                    if classic {
                        Marker(String(localized: "選的位置"), coordinate: pin)
                    } else {
                        Annotation("", coordinate: pin, anchor: .bottom) {
                            TravelPickPinView(ink: ink, styled: styledPin)
                        }
                    }
                }
            }
            .mapStyle(.standard(elevation: .flat, emphasis: .muted))
            .onTapGesture { point in
                if let coordinate = proxy.convert(point, from: .local) {
                    placePin(at: coordinate)
                }
            }
        }
        .frame(height: 180)
        .clipShape(RoundedRectangle(cornerRadius: DoodleTokens.cardRadius, style: .continuous))
        .overlay(alignment: .topLeading) {
            DoodleStickerChip(
                text: pinStickerText,
                fill: theme.gold,
                textColor: theme.ink,
                tilt: -1.2,
                font: .doodleHandwrite(13)
            )
            .padding(10)
            .allowsHitTesting(false)
        }
        .doodleCardStyle(background: theme.paper)
        .doodleShadowOffsetPadding()
        .accessibilityLabel(String(localized: "地圖，點一下放上圖釘"))
    }

    private var pinStickerText: String {
        guard pinCoordinate != nil else { return String(localized: "點一下地圖放上圖釘") }
        if isGeocodingPin { return String(localized: "正在找地名…") }
        if let info = pinInfo {
            let parts = [info.adminArea, info.locality].filter { !$0.isEmpty }
            if !parts.isEmpty { return parts.joined(separator: "・") }
            if !info.name.isEmpty { return info.name }
        }
        return String(localized: "已放上圖釘")
    }

    private var confirmPinButton: some View {
        Button {
            confirmPin()
        } label: {
            HStack(spacing: 8) {
                if isGeocodingPin {
                    ProgressView().tint(theme.ink)
                }
                Text("用這個位置")
            }
        }
        .buttonStyle(.doodle(.primary, fullWidth: true))
        .disabled(pinCoordinate == nil || isGeocodingPin)
    }

    // MARK: 這幾張照片

    private var contextCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("這 \(contextThumbnails.count) 張照片會放在這個地點")
                .parentFont(.doodleHandwrite(13))
                .parentInkSoft()
            HStack(spacing: 12) {
                ForEach(Array(contextThumbnails.prefix(5).enumerated()), id: \.offset) { _, image in
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 56, height: 56)
                        .modifier(DoodlePhotoFrame(
                            shape: RoundedRectangle(cornerRadius: 10, style: .continuous),
                            legacyLineWidth: 2,
                            classicStroke: .clearColor
                        ))
                }
                if contextThumbnails.count > 5 {
                    Text("+\(contextThumbnails.count - 5)")
                        .parentFont(.doodleDisplay(14))
                        .parentInkSoft()
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle(background: theme.paper)
        .doodleShadowOffsetPadding()
    }

    // MARK: 動作

    private func pick(_ suggestion: TravelPlaceSearchModel.Suggestion) {
        guard !isResolving else { return }
        isResolving = true
        searchFocused = false
        Task {
            defer { isResolving = false }
            do {
                let picked = try await search.resolve(suggestion)
                onPick(picked)
                dismiss()
            } catch {
                showError = true
            }
        }
    }

    private func placePin(at coordinate: CLLocationCoordinate2D) {
        pinCoordinate = coordinate
        pinInfo = nil
        geocodeTask?.cancel()
        isGeocodingPin = true
        let locale = TravelImportService.preferredLocale()
        geocodeTask = Task {
            // 連續點地圖：先 debounce 0.4 秒再排進 TravelGeocoder 的序列鏈，
            // 每次點擊不會都真的打一次 CLGeocoder（Apple 配額很小）。
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            let info = try? await TravelGeocoder.shared.lookup(
                latitude: coordinate.latitude,
                longitude: coordinate.longitude,
                locale: locale
            )
            guard !Task.isCancelled else { return }
            pinInfo = info
            isGeocodingPin = false
        }
    }

    private func confirmPin() {
        guard let coordinate = pinCoordinate else { return }
        let info = pinInfo
        let name = (info?.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        onPick(TravelPickedPlace(
            name: name.isEmpty ? TravelImportService.unnamedPlaceName : name,
            countryCode: info?.countryCode ?? "",
            adminArea: info?.adminArea ?? "",
            locality: info?.locality ?? "",
            latitude: coordinate.latitude,
            longitude: coordinate.longitude
        ))
        dismiss()
    }
}

// MARK: - 圖釘（地圖卡上放的那一枚）

/// 手繪風圖釘：黃底圓格＋ink 邊＋小尾巴，微旋。（不讀 Environment，
/// 讓 Map Annotation 的 Sendable closure 可以直接建。）
private struct TravelPickPinView: View {
    let ink: Color
    /// 1.17 第 5 批：B／C 的畫法（同 TravelPhotoPin 的 B／C）；nil＝1.16 手繪 A 原樣。
    var styled: Styled? = nil

    struct Styled: Sendable {
        let face: Color
        let icon: Color
        let borderWidth: CGFloat
    }

    var body: some View {
        if let styled {
            styledBody(styled)
        } else {
            legacyBody
        }
    }

    private func styledBody(_ styled: Styled) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return VStack(spacing: -2) {
            Image(systemName: "sun.max")
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(styled.icon)
                .frame(width: 44, height: 44)
                .background(shape.fill(styled.face))
                .overlay(shape.strokeBorder(Color.white, lineWidth: styled.borderWidth))
            Triangle()
                .fill(Color.white)
                .frame(width: 14, height: 10)
        }
        .compositingGroup()
        .shadow(color: Color.black.opacity(0.22), radius: 4, x: 0, y: 3)
    }

    private var legacyBody: some View {
        VStack(spacing: -2) {
            Image(systemName: "sun.max")
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(ink)
                .frame(width: 44, height: 44)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(LinearGradient(
                            colors: [Color(red: 0.72, green: 0.83, blue: 0.94), Color(red: 0.97, green: 0.90, blue: 0.63)],
                            startPoint: .topLeading, endPoint: .bottomTrailing
                        ))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(ink, lineWidth: 2.5)
                )
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(ink)
                        .offset(x: 2, y: 2)
                )
            Triangle()
                .fill(ink)
                .frame(width: 16, height: 10)
        }
        .rotationEffect(.degrees(-3), anchor: .bottom)
    }

    private struct Triangle: Shape {
        func path(in rect: CGRect) -> Path {
            var p = Path()
            p.move(to: CGPoint(x: rect.minX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
            p.closeSubpath()
            return p
        }
    }
}

#if DEBUG
#Preview("手動選地點") {
    TravelPickPlaceSheet(initialQuery: "國際通") { _ in }
}
#endif
