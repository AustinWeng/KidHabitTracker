import SwiftUI
import MapKit
import UIKit

// MARK: - 入口卡迷你地圖（Dashboard artboard）

/// 家長總覽「旅行回憶」入口卡的迷你地圖：MKMapSnapshotter 在背景產一張淡色
/// 平面圖，自己把群集小圖釘畫上去，PNG 快取到 Caches/TravelSnapshot/<key>.png
/// （key＝地點數＋最後 updatedAt＋尺寸＋scale）。離線／失敗顯示 creamDeep 佔位。
struct TravelMiniMapView: View {
    let trips: [TravelTrip]
    var height: CGFloat = 155

    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?

    private var points: [TravelMapSnapshotRenderer.Point] {
        trips.flatMap { $0.sortedPlaces }
            .filter(\.hasCoordinate)
            .map { TravelMapSnapshotRenderer.Point(id: $0.id, latitude: $0.latitude, longitude: $0.longitude) }
    }

    /// 地點或旅行任何一筆改過就換 key（快取自動失效）。
    private var lastUpdated: Date {
        let placeDates = trips.flatMap { $0.sortedPlaces }.map(\.updatedAt)
        return (placeDates + trips.map(\.updatedAt)).max() ?? .distantPast
    }

    var body: some View {
        let radius: CGFloat = parentStyle == .classic ? 12 : 16
        GeometryReader { geo in
            let width = max(geo.size.width.rounded(), 1)
            let key = TravelMapSnapshotRenderer.cacheKey(
                placeCount: points.count,
                lastUpdated: lastUpdated,
                width: width,
                height: height,
                scale: displayScale
            )
            ZStack {
                theme.creamDeep
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: "map")
                        .font(.system(size: 28, weight: .bold))
                        .foregroundStyle(theme.ink.opacity(0.25))
                }
            }
            .frame(width: geo.size.width, height: height)
            .clipped()
            .task(id: key) {
                await load(key: key, size: CGSize(width: width, height: height))
            }
        }
        .frame(height: height)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .stroke(theme.ink, lineWidth: parentStyle == .classic ? 0 : 2.5)
        )
        .accessibilityLabel("去過的地方迷你地圖")
    }

    private func load(key: String, size: CGSize) async {
        if let cached = await TravelMapSnapshotRenderer.cachedImage(key: key) {
            image = cached
            return
        }
        let style = TravelMapSnapshotRenderer.PinStyle(
            ink: UIColor(theme.ink),
            fill: UIColor(theme.yellow),
            single: UIColor(theme.pink),
            tint: UIColor(theme.primary),
            classic: parentStyle == .classic
        )
        let rendered = await TravelMapSnapshotRenderer.render(
            points: points, size: size, scale: displayScale, style: style, key: key
        )
        guard !Task.isCancelled else { return }
        if let rendered { image = rendered }
    }
}

// MARK: - 快照產生器

enum TravelMapSnapshotRenderer {
    struct Point: Sendable, Hashable {
        let id: UUID
        let latitude: Double
        let longitude: Double
    }

    struct PinStyle: Sendable {
        let ink: UIColor
        let fill: UIColor
        let single: UIColor
        let tint: UIColor
        let classic: Bool
    }

    private struct Pin: Sendable {
        let point: CGPoint
        let count: Int
    }

    static var directory: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return caches.appendingPathComponent("TravelSnapshot", isDirectory: true)
    }

    /// 畫法改版時 +1，舊快照自動作廢。
    static let cacheVersion = 3

    static func cacheKey(placeCount: Int, lastUpdated: Date, width: CGFloat, height: CGFloat, scale: CGFloat) -> String {
        "v\(cacheVersion)-\(placeCount)-\(Int(lastUpdated.timeIntervalSince1970))-\(Int(width))x\(Int(height))@\(Int(scale))"
    }

    static func fileURL(key: String) -> URL {
        directory.appendingPathComponent(key).appendingPathExtension("png")
    }

    /// 磁碟快取（背景讀）。
    static func cachedImage(key: String) async -> UIImage? {
        let url = fileURL(key: key)
        return await Task.detached(priority: .utility) { () -> UIImage? in
            guard let data = try? Data(contentsOf: url) else { return nil }
            return UIImage(data: data)
        }.value
    }

    /// MKMapSnapshotter（網路）→ 群集 → 背景畫圖釘 → PNG 落快取。失敗回 nil。
    /// 快照本身在 MainActor 取（snapshotter 的 completion 是 UI actor），
    /// 座標換算完只把 Sendable 的圖＋點位丟去背景畫。
    @MainActor
    static func render(points: [Point], size: CGSize, scale: CGFloat, style: PinStyle, key: String) async -> UIImage? {
        guard size.width >= 1, size.height >= 1 else { return nil }
        let coordinates = points.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
        var region = TravelMapGeometry.region(fitting: coordinates)
        // 寬幅（≈2:1）快照的垂直留白很薄，最北的圖釘（面在點的上方 40pt）
        // 會被上緣切掉：緯度跨度放大 15%、中心往北偏 12%，給圖釘留頭。
        region.center.latitude = min(region.center.latitude + region.span.latitudeDelta * 0.12, 80)
        region.span.latitudeDelta = min(region.span.latitudeDelta * 1.15, 170)

        let options = MKMapSnapshotter.Options()
        let configuration = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
        configuration.pointOfInterestFilter = .excludingAll
        options.preferredConfiguration = configuration
        options.region = region
        options.size = size
        options.traitCollection = UITraitCollection { traits in
            traits.displayScale = scale
            traits.userInterfaceStyle = .light
        }

        guard let snapshot = try? await MKMapSnapshotter(options: options).start() else { return nil }

        // 合併規則同地圖分頁：可視經度跨度 / 6 的網格＋相鄰格修正。
        let cells = TravelMapGeometry.clusterPins(
            points: points.map { (id: $0.id, lat: $0.latitude, lon: $0.longitude) },
            cellDegrees: TravelMapGeometry.clusterCellDegrees(for: region)
        )
        let pins = cells.map { cell in
            Pin(
                point: snapshot.point(for: CLLocationCoordinate2D(latitude: cell.lat, longitude: cell.lon)),
                count: cell.ids.count
            )
        }
        let base = snapshot.image
        let image = await Task.detached(priority: .userInitiated) { () -> UIImage in
            draw(base: base, pins: pins, size: size, scale: scale, style: style)
        }.value

        let url = fileURL(key: key)
        Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? image.pngData()?.write(to: url, options: .atomic)
            prune(keepingKey: key)
        }
        return image
    }

    /// 只留目前這張，其他舊快照掃掉。
    private static func prune(keepingKey key: String) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
        for name in names where (name as NSString).deletingPathExtension != key {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    // MARK: 畫圖釘（0.75 倍的 TravelPhotoPin：面 33、圓角 9、ink 2 邊、尾巴 12×7.5）

    private static func draw(base: UIImage, pins: [Pin], size: CGSize, scale: CGFloat, style: PinStyle) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.image { context in
            base.draw(in: CGRect(origin: .zero, size: size))
            let cg = context.cgContext
            for (index, pin) in pins.enumerated() {
                drawPin(pin, index: index, in: cg, style: style)
            }
        }
    }

    private static func drawPin(_ pin: Pin, index: Int, in cg: CGContext, style: PinStyle) {
        cg.saveGState()
        cg.translateBy(x: pin.point.x, y: pin.point.y)

        if style.classic {
            // 經典風：小圓 marker（tint 底、白邊、數字）。
            let r: CGFloat = 12
            let rect = CGRect(x: -r, y: -2 * r - 4, width: 2 * r, height: 2 * r)
            cg.setFillColor(style.tint.cgColor)
            cg.fillEllipse(in: rect)
            cg.setStrokeColor(UIColor.white.cgColor)
            cg.setLineWidth(2)
            cg.strokeEllipse(in: rect)
            cg.move(to: CGPoint(x: -4, y: -4))
            cg.addLine(to: .zero)
            cg.addLine(to: CGPoint(x: 4, y: -4))
            cg.closePath()
            cg.setFillColor(style.tint.cgColor)
            cg.fillPath()
            if pin.count > 1 {
                drawCount(pin.count, in: rect, color: .white, fontSize: 12)
            }
            cg.restoreGState()
            return
        }

        // 塗鴉風：以尾巴尖端為軸微旋（-3° / 8° / -14° 輪流，同設計稿 tilt）。
        let tilts: [CGFloat] = [-3, 8, -14]
        cg.rotate(by: tilts[index % tilts.count] * .pi / 180)
        let side: CGFloat = 33
        let radius: CGFloat = 9
        let tailHeight: CGFloat = 7.5
        let tailWidth: CGFloat = 12
        let faceRect = CGRect(x: -side / 2, y: -tailHeight - side + 1, width: side, height: side)
        let facePath = UIBezierPath(roundedRect: faceRect, cornerRadius: radius).cgPath

        // 硬陰影
        cg.setFillColor(style.ink.cgColor)
        cg.addPath(UIBezierPath(roundedRect: faceRect.offsetBy(dx: 1.5, dy: 1.5), cornerRadius: radius).cgPath)
        cg.fillPath()
        // 尾巴
        cg.move(to: CGPoint(x: -tailWidth / 2, y: -tailHeight))
        cg.addLine(to: .zero)
        cg.addLine(to: CGPoint(x: tailWidth / 2, y: -tailHeight))
        cg.closePath()
        cg.fillPath()
        // 面
        cg.setFillColor((pin.count > 1 ? style.fill : style.single).cgColor)
        cg.addPath(facePath)
        cg.fillPath()
        cg.setStrokeColor(style.ink.cgColor)
        cg.setLineWidth(2)
        cg.addPath(facePath)
        cg.strokePath()
        if pin.count > 1 {
            drawCount(pin.count, in: faceRect, color: style.ink, fontSize: 14)
        }
        cg.restoreGState()
    }

    private static func drawCount(_ count: Int, in rect: CGRect, color: UIColor, fontSize: CGFloat) {
        let font = UIFont(name: "Fredoka-Bold", size: fontSize) ?? UIFont.systemFont(ofSize: fontSize, weight: .bold)
        let text = NSAttributedString(string: "\(count)", attributes: [.font: font, .foregroundColor: color])
        let textSize = text.size()
        text.draw(at: CGPoint(x: rect.midX - textSize.width / 2, y: rect.midY - textSize.height / 2))
    }
}
