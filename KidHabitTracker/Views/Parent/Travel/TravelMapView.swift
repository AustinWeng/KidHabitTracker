import SwiftUI
import MapKit
import SwiftData

// MARK: - 地圖幾何（純函數；地圖頁、旅程局部圖、入口卡迷你地圖共用）

enum TravelMapGeometry {
    /// 沒有任何地點時的預設鏡頭：東亞（台灣、日本都看得到）。
    static var eastAsia: MKCoordinateRegion {
        MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 22, longitude: 128),
            span: MKCoordinateSpan(latitudeDelta: 46, longitudeDelta: 46)
        )
    }

    /// 所有地點的 bounding box 每邊加 `paddingFraction` 的留白；跨度不足
    /// `minimumSpan`（度）時撐到最小值（單一地點也看得到周邊）。
    static func region(
        fitting coordinates: [CLLocationCoordinate2D],
        paddingFraction: Double = 0.3,
        minimumSpan: Double = 1.5
    ) -> MKCoordinateRegion {
        guard let first = coordinates.first else { return eastAsia }
        var minLat = first.latitude, maxLat = first.latitude
        var minLon = first.longitude, maxLon = first.longitude
        for c in coordinates.dropFirst() {
            minLat = min(minLat, c.latitude)
            maxLat = max(maxLat, c.latitude)
            minLon = min(minLon, c.longitude)
            maxLon = max(maxLon, c.longitude)
        }
        let latDelta = min(max((maxLat - minLat) * (1 + 2 * paddingFraction), minimumSpan), 170)
        let lonDelta = min(max((maxLon - minLon) * (1 + 2 * paddingFraction), minimumSpan), 350)
        return MKCoordinateRegion(
            center: CLLocationCoordinate2D(
                latitude: (minLat + maxLat) / 2,
                longitude: (minLon + maxLon) / 2
            ),
            span: MKCoordinateSpan(latitudeDelta: latDelta, longitudeDelta: lonDelta)
        )
    }

    /// 地圖縮放時的網格合併尺寸：目前可視經度跨度的 1/6。
    static func clusterCellDegrees(for region: MKCoordinateRegion) -> Double {
        max(region.span.longitudeDelta / 6, 0.0001)
    }

    /// 可視範圍內 Annotation 超過這個數就把 cell 放大到 span/4（保險，免得街道
    /// 層級一次建幾百顆 hosted view）。
    static let maxVisiblePins = 150

    /// `region` 各邊外擴 `paddingFraction` 個 span（預設 1 = 上下左右各多一個畫面，
    /// 平移到手勢結束前不會出現空白區）後，(lat, lon) 是否在裡面。
    /// 經度跨越 ±180° 時兩段分開判；跨度 ≥ 120° 視為世界級視野，一律 true。
    static func contains(
        _ region: MKCoordinateRegion,
        latitude: Double,
        longitude: Double,
        paddingFraction: Double = 1
    ) -> Bool {
        let latHalf = region.span.latitudeDelta * (0.5 + paddingFraction)
        let lonHalf = region.span.longitudeDelta * (0.5 + paddingFraction)
        if region.span.longitudeDelta >= 120 || lonHalf >= 180 { return true }
        guard abs(latitude - region.center.latitude) <= latHalf else { return false }
        var delta = longitude - region.center.longitude
        if delta > 180 { delta -= 360 }
        if delta < -180 { delta += 360 }
        return abs(delta) <= lonHalf
    }

    typealias PinCell = (lat: Double, lon: Double, ids: [UUID])

    /// 圖釘合併＝`TravelPlaceClustering.gridClusters` ＋ 邊界修正：兩格質心
    /// 的經緯度距離 < 0.8 cell 就再併一次，免得同一區的地點剛好跨在格線兩側
    /// 被拆成兩顆（例：台南安平 120.16° 與三仙台 121.41° 在 5° 網格會落在
    /// 相鄰兩格）。純函數，輸出順序跟 gridClusters 一致（先出現的格為主）。
    static func clusterPins(points: [(id: UUID, lat: Double, lon: Double)], cellDegrees: Double) -> [PinCell] {
        let cells = TravelPlaceClustering.gridClusters(points: points, cellDegrees: cellDegrees)
        guard cellDegrees > 0, cells.count > 1 else { return cells }
        let threshold = cellDegrees * 0.8
        var merged: [PinCell] = []
        for cell in cells {
            if let index = merged.firstIndex(where: { hypot($0.lat - cell.lat, $0.lon - cell.lon) < threshold }) {
                let existing = merged[index]
                let n1 = Double(existing.ids.count)
                let n2 = Double(cell.ids.count)
                merged[index] = (
                    lat: (existing.lat * n1 + cell.lat * n2) / (n1 + n2),
                    lon: (existing.lon * n1 + cell.lon * n2) / (n1 + n2),
                    ids: existing.ids + cell.ids
                )
            } else {
                merged.append(cell)
            }
        }
        return merged
    }
}

// MARK: - 地圖分頁（Main artboard）

/// 淡色平面地圖（muted、無興趣點）＋照片貼紙圖釘；縮小時同格合併成「N 個回憶」。
/// 點單一圖釘 → 地點卡；點群集 → 鏡頭拉近。底部浮一張 cream 摘要卡
/// （國旗列＋「N 個地方・M 趟旅行」＋最近一趟）。Classic 風格：Marker 取代貼紙。
struct TravelMapView: View {
    let trips: [TravelTrip]
    var onSelectPlace: (TravelPlace) -> Void

    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var parentStyle

    @State private var position: MapCameraPosition
    @State private var visibleRegion: MKCoordinateRegion
    @State private var cellDegrees: Double
    @State private var classicSelection: UUID?

    /// 有座標的地點／國碼／地點數在 init 算一次（trips 變了父層會重建 view），
    /// 不在每次 camera change 的 body 重算三遍。
    private let locatedPlaces: [TravelPlace]
    private let countryCodes: [String]
    private let placeCount: Int

    init(trips: [TravelTrip], onSelectPlace: @escaping (TravelPlace) -> Void) {
        self.trips = trips
        self.onSelectPlace = onSelectPlace
        let located = trips.flatMap { $0.sortedPlaces }.filter(\.hasCoordinate)
        self.locatedPlaces = located
        self.countryCodes = TravelText.countryCodes(in: trips)
        self.placeCount = trips.reduce(0) { $0 + $1.placeCount }
        let fitted = TravelMapGeometry.region(fitting: located.compactMap(\.coordinate))
        #if DEBUG
        // 截圖鉤子 -screenshotTravelMapFocus=N：沒帶參數時回 nil，鏡頭與正式版相同。
        let region = TravelMapScreenshotHook.focusRegion(in: trips) ?? fitted
        #else
        let region = fitted
        #endif
        _position = State(initialValue: .region(region))
        _visibleRegion = State(initialValue: region)
        _cellDegrees = State(initialValue: TravelMapGeometry.clusterCellDegrees(for: region))
    }

    // MARK: Clusters

    private struct PinCluster: Identifiable {
        let id: String
        let coordinate: CLLocationCoordinate2D
        let places: [TravelPlace]
    }

    /// 只對可視範圍（外擴一個畫面）內的地點建 Annotation；SwiftUI Map 不回收
    /// annotation view，累積幾百個地點時放大到街道層級才不會全部建出來。
    private var visiblePlaces: [TravelPlace] {
        let region = visibleRegion
        return locatedPlaces.filter {
            TravelMapGeometry.contains(region, latitude: $0.latitude, longitude: $0.longitude)
        }
    }

    private var clusters: [PinCluster] {
        let places = visiblePlaces
        let byID = Dictionary(places.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var cell = cellDegrees
        if places.count > TravelMapGeometry.maxVisiblePins {
            cell = max(cell, visibleRegion.span.longitudeDelta / 4)
        }
        let cells = TravelMapGeometry.clusterPins(
            points: places.map { (id: $0.id, lat: $0.latitude, lon: $0.longitude) },
            cellDegrees: cell
        )
        return cells.map { cell in
            PinCluster(
                id: cell.ids.map(\.uuidString).sorted().joined(separator: "|"),
                coordinate: CLLocationCoordinate2D(latitude: cell.lat, longitude: cell.lon),
                places: cell.ids.compactMap { byID[$0] }
            )
        }
    }

    // MARK: Body

    var body: some View {
        let radius: CGFloat = parentStyle == .classic ? 12 : DoodleTokens.cardRadius
        // 摘要卡走 safeAreaInset：MapKit 會把 Apple 標誌與「法律資訊」連結
        // 上移到卡片之上（條款要求不得遮蔽），地圖仍畫滿整張卡。
        mapContent
            .safeAreaInset(edge: .bottom) {
                summaryCard
                    .padding(12)
            }
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .doodleCardStyle(background: theme.blue, cornerRadius: radius)
        .padding(.trailing, DoodleTokens.shadowOffset.width)
        .padding(.bottom, DoodleTokens.shadowOffset.height)
    }

    @ViewBuilder
    private var mapContent: some View {
        if parentStyle == .classic {
            classicMap
        } else {
            doodleMap
        }
    }

    private var doodleMap: some View {
        Map(position: $position, interactionModes: [.pan, .zoom]) {
            ForEach(clusters) { cluster in
                Annotation(coordinate: cluster.coordinate, anchor: .bottom) {
                    pinButton(for: cluster)
                } label: {
                    EmptyView()
                }
            }
        }
        .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll, showsTraffic: false))
        .mapControlVisibility(.hidden)
        .onMapCameraChange(frequency: .onEnd) { context in
            visibleRegion = context.region
            cellDegrees = TravelMapGeometry.clusterCellDegrees(for: context.region)
        }
    }

    private var classicMap: some View {
        Map(position: $position, interactionModes: [.pan, .zoom], selection: $classicSelection) {
            ForEach(visiblePlaces, id: \.id) { place in
                if let coordinate = place.coordinate {
                    Marker(place.name, coordinate: coordinate)
                        .tint(theme.primary)
                        .tag(place.id)
                }
            }
        }
        .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll, showsTraffic: false))
        .mapControlVisibility(.hidden)
        .onMapCameraChange(frequency: .onEnd) { context in
            visibleRegion = context.region
        }
        .onChange(of: classicSelection) { _, id in
            guard let id, let place = locatedPlaces.first(where: { $0.id == id }) else { return }
            classicSelection = nil
            onSelectPlace(place)
        }
    }

    private func pinButton(for cluster: PinCluster) -> some View {
        Button {
            if cluster.places.count == 1, let place = cluster.places.first {
                onSelectPlace(place)
            } else {
                zoom(to: cluster)
            }
        } label: {
            if cluster.places.count == 1, let place = cluster.places.first {
                TravelPlacePin(place: place)
            } else {
                TravelPhotoPin(thumbnail: nil, count: cluster.places.count)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(pinAccessibilityLabel(for: cluster))
        .accessibilityHint(
            cluster.places.count == 1
                ? String(localized: "打開地點卡")
                : String(localized: "點一下拉近")
        )
    }

    /// 單點：「回憶章：美麗海水族館，2025年7月」；群集：「沖繩縣・3 個回憶」
    ///（最多地點所在的一級行政區；沒有就只講數量）。
    private func pinAccessibilityLabel(for cluster: PinCluster) -> String {
        if cluster.places.count == 1, let place = cluster.places.first {
            return String(localized: "回憶章：\(place.name)，\(TravelText.monthYear(place.visitedAt))")
        }
        let count = cluster.places.count
        if let area = TravelText.dominantAdminArea(in: cluster.places) {
            return String(localized: "\(area)・\(count) 個回憶")
        }
        return String(localized: "\(count) 個回憶")
    }

    /// 群集 → 鏡頭拉近到該群集的 bounding region；若拉近後幾乎沒變（同格再點）
    /// 就直接縮到目前跨度的 1/2.5，保證每次點都有進展。
    private func zoom(to cluster: PinCluster) {
        var target = TravelMapGeometry.region(
            fitting: cluster.places.compactMap(\.coordinate),
            minimumSpan: 0.02
        )
        let current = visibleRegion.span
        if target.span.longitudeDelta >= current.longitudeDelta * 0.9 {
            target.span = MKCoordinateSpan(
                latitudeDelta: current.latitudeDelta / 2.5,
                longitudeDelta: current.longitudeDelta / 2.5
            )
        }
        withAnimation(.easeInOut(duration: 0.5)) {
            position = .region(target)
        }
    }

    // MARK: Summary card

    private var summaryCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                if !countryCodes.isEmpty {
                    TravelFlagRow(countryCodes: countryCodes)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("去過的地方")
                        .parentFont(.doodleBody(12))
                        .parentInkSoft()
                    // 數字用 display 字體所以拆成五個 Text；VoiceOver 只唸一句。
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text("\(placeCount)")
                            .parentFont(.doodleDisplay(22))
                            .parentInk()
                        Text("個地方")
                            .parentFont(.doodleHandwrite(16))
                            .parentInk()
                        Text("・")
                            .parentFont(.doodleHandwrite(16))
                            .parentInk()
                            .accessibilityHidden(true)
                        Text("\(trips.count)")
                            .parentFont(.doodleDisplay(22))
                            .parentInk()
                        Text("趟旅行")
                            .parentFont(.doodleHandwrite(16))
                            .parentInk()
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(String(localized: "去過 \(placeCount) 個地方、\(trips.count) 趟旅行"))
                }
            }
            if let recent = TravelText.recentTripLine(in: trips) {
                Text(recent)
                    .parentFont(.doodleBody(13))
                    .parentInkSoft()
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle(background: theme.cream)
        .padding(.trailing, DoodleTokens.shadowOffset.width)
        .padding(.bottom, DoodleTokens.shadowOffset.height)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - 截圖鉤子：地圖聚焦單趟旅行

#if DEBUG
/// `-screenshotTravelMapFocus=<tripIndex>`（配 -screenshotMode）：地圖初始鏡頭改對準
/// 第 N 趟旅行的地點（0 起；`trips` 就是 TravelMemoryView 的 @Query 順序＝startDate
/// 降冪，與 `-screenshotTravelIndex` 同口徑。示範資料：0 回阿嬤家、1 台東暑假、
/// 2 東京春假、3 沖繩親子遊）。預設鏡頭的 1.5° 最小跨度會把同一趟的地點併成
/// 數字群集，這裡把最小跨度降到 0.05°，沖繩三站（約 50 km）各自是一張照片貼紙。
/// 沒帶參數、索引越界或那趟沒有座標時回 nil，走原本的全體地點鏡頭。
enum TravelMapScreenshotHook {
    static let argumentPrefix = "-screenshotTravelMapFocus="

    static var requestedTripIndex: Int? {
        let args = ProcessInfo.processInfo.arguments
        guard args.contains("-screenshotMode"),
              let raw = args.first(where: { $0.hasPrefix(argumentPrefix) }) else { return nil }
        return Int(raw.dropFirst(argumentPrefix.count))
    }

    static func focusRegion(in trips: [TravelTrip]) -> MKCoordinateRegion? {
        guard let index = requestedTripIndex, trips.indices.contains(index) else { return nil }
        let coordinates = trips[index].sortedPlaces.compactMap(\.coordinate)
        guard !coordinates.isEmpty else { return nil }
        var region = TravelMapGeometry.region(fitting: coordinates, paddingFraction: 0.45, minimumSpan: 0.05)
        // 貼紙以尾巴尖端（anchor .bottom）釘在座標上、往上長 54pt：鏡頭中心略往北移，
        // 最北那張貼紙才不會頂到地圖卡上緣。
        region.center.latitude += region.span.latitudeDelta * 0.05
        return region
    }
}
#endif

// MARK: - 國旗列

/// 去過的國家：白底圓形＋ink 邊＋國旗 emoji（TravelFlag）。無法轉成國旗的碼略過。
struct TravelFlagRow: View {
    let countryCodes: [String]
    var size: CGFloat = 34

    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var parentStyle

    var body: some View {
        HStack(spacing: 8) {
            ForEach(countryCodes, id: \.self) { code in
                if let flag = TravelFlag.emoji(countryCode: code) {
                    Text(flag)
                        .font(.system(size: size * 0.53))
                        .frame(width: size, height: size)
                        .background(Circle().fill(Color.white))
                        .overlay(
                            Circle().stroke(
                                parentStyle == .classic ? Color.secondary.opacity(0.3) : theme.ink,
                                lineWidth: parentStyle == .classic ? 1 : 2
                            )
                        )
                        .accessibilityLabel(
                            Locale.current.localizedString(forRegionCode: code) ?? code
                        )
                }
            }
        }
    }
}
