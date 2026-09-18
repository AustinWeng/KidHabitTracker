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

    init(trips: [TravelTrip], onSelectPlace: @escaping (TravelPlace) -> Void) {
        self.trips = trips
        self.onSelectPlace = onSelectPlace
        let coordinates = trips.flatMap { $0.sortedPlaces }.compactMap(\.coordinate)
        let region = TravelMapGeometry.region(fitting: coordinates)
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

    private var locatedPlaces: [TravelPlace] {
        trips.flatMap { $0.sortedPlaces }.filter(\.hasCoordinate)
    }

    private var clusters: [PinCluster] {
        let places = locatedPlaces
        let byID = Dictionary(places.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let cells = TravelMapGeometry.clusterPins(
            points: places.map { (id: $0.id, lat: $0.latitude, lon: $0.longitude) },
            cellDegrees: cellDegrees
        )
        return cells.map { cell in
            PinCluster(
                id: cell.ids.map(\.uuidString).sorted().joined(separator: "|"),
                coordinate: CLLocationCoordinate2D(latitude: cell.lat, longitude: cell.lon),
                places: cell.ids.compactMap { byID[$0] }
            )
        }
    }

    private var placeCount: Int { trips.reduce(0) { $0 + $1.placeCount } }

    // MARK: Body

    var body: some View {
        let radius: CGFloat = parentStyle == .classic ? 12 : DoodleTokens.cardRadius
        ZStack(alignment: .bottom) {
            mapContent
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
            ForEach(locatedPlaces, id: \.id) { place in
                if let coordinate = place.coordinate {
                    Marker(place.name, coordinate: coordinate)
                        .tint(theme.primary)
                        .tag(place.id)
                }
            }
        }
        .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll, showsTraffic: false))
        .mapControlVisibility(.hidden)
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
        .accessibilityLabel(
            cluster.places.count == 1
                ? cluster.places[0].name
                : String(localized: "\(cluster.places.count) 個回憶")
        )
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
                let codes = TravelText.countryCodes(in: trips)
                if !codes.isEmpty {
                    TravelFlagRow(countryCodes: codes)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("去過的地方")
                        .parentFont(.doodleBody(12))
                        .parentInkSoft()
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
                        Text("\(trips.count)")
                            .parentFont(.doodleDisplay(22))
                            .parentInk()
                        Text("趟旅行")
                            .parentFont(.doodleHandwrite(16))
                            .parentInk()
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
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
    }
}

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
