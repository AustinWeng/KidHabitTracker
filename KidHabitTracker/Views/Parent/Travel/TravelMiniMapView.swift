import SwiftUI
import MapKit
import UIKit

// MARK: - 入口卡迷你地圖（Dashboard artboard）

/// 家長總覽「旅行回憶」入口卡的迷你地圖：MKMapSnapshotter 在背景產一張淡色
/// 平面圖，自己把群集小圖釘畫上去，PNG 快取到 Caches/TravelSnapshot/<key>.png
/// （key＝地點數＋最後 updatedAt＋尺寸＋scale＋圖釘風格／主題）。離線／失敗顯示 creamDeep 佔位。
struct TravelMiniMapView: View {
    let trips: [TravelTrip]
    var height: CGFloat = 155

    @Environment(\.doodleTheme) private var theme
    @Environment(\.doodlePalette) private var palette
    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.displayScale) private var displayScale
    /// 1.17 第 5 批：B／C 的外框與快照圖釘不再有墨框、硬陰影與旋轉（§2.3、§5.2）。
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens
    @State private var image: UIImage?

    private var isStyled: Bool { parentStyle != .classic && !visualStyle.isLegacyLook }

    /// 圖釘畫法（classic 圓 marker vs 塗鴉貼紙）與主題色都進 key，
    /// 家長切風格／換主題後快照跟著失效。
    /// 1.17：B／C 各自一種畫法（`b`／`s`），經典簡約兩條路維持 1.16 的 `c`／`d`（同一把 key，
    /// 1.16 留下的快照照用）；所以 `cacheVersion` 不必加一。
    private var styleID: String {
        let drawing: String
        if parentStyle == .classic {
            drawing = "c"
        } else {
            switch visualStyle {
            case .candy:     drawing = "b"
            case .storybook: drawing = "s"
            case .classic, .doodle: drawing = "d"
            }
        }
        return "\(drawing)-\(palette.rawValue)"
    }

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
            // 寬度四捨五入到 8pt 網格，layout 抖動不會一直換 key；首次 layout
            // 回報 0 寬時不出請求（load 端 guard）。
            let width = max((geo.size.width / 8).rounded() * 8, 1)
            let key = TravelMapSnapshotRenderer.cacheKey(
                placeCount: points.count,
                lastUpdated: lastUpdated,
                width: width,
                height: height,
                scale: displayScale,
                styleID: styleID
            )
            ZStack {
                theme.creamDeep
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else if isStyled {
                    // B／C：佔位圖示用實色次要字（不用 25% 半透明的墨色）。
                    Image(systemName: "map")
                        .font(.system(size: 28, weight: .bold))
                        .foregroundStyle(tokens.inkSoft)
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
        .modifier(DoodlePhotoFrame(
            shape: RoundedRectangle(cornerRadius: radius, style: .continuous),
            legacyLineWidth: 2.5
        ))
        .accessibilityLabel("去過的地方迷你地圖")
    }

    private func load(key: String, size: CGSize) async {
        // GeometryReader 首次可能回 0 寬：不為 1×155 的假尺寸打網路。
        guard size.width >= 50 else { return }
        if let cached = await TravelMapSnapshotRenderer.cachedImage(key: key) {
            image = cached
            return
        }
        let style = TravelMapSnapshotRenderer.PinStyle(
            ink: UIColor(theme.ink),
            fill: UIColor(theme.yellow),
            single: UIColor(theme.pink),
            tint: UIColor(theme.primary),
            classic: parentStyle == .classic,
            styled: isStyled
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
        /// 1.17 B／C：白色貼紙邊＋柔影、不旋轉、沒有墨框與硬陰影。
        var styled: Bool = false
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
    static let cacheVersion = 4

    /// 磁碟上保留最近幾張（iPad 直橫向、Split View 各一個尺寸，來回切換不重抓）。
    static let keptSnapshotCount = 3

    /// `styleID`：圖釘畫法＋主題（例 "d-pink"／"c-blue"），切風格／換主題後快照失效。
    static func cacheKey(
        placeCount: Int, lastUpdated: Date, width: CGFloat, height: CGFloat, scale: CGFloat, styleID: String
    ) -> String {
        "v\(cacheVersion)-\(placeCount)-\(Int(lastUpdated.timeIntervalSince1970))-\(Int(width))x\(Int(height))@\(Int(scale))-\(styleID)"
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

        // key 在渲染中途已換（旋轉、剛編輯完）：舊 task 不落檔、不 prune，
        // 免得把新 task 剛寫好的 PNG 掃掉。
        guard !Task.isCancelled else { return nil }
        let url = fileURL(key: key)
        Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? image.pngData()?.write(to: url, options: .atomic)
            prune(keepingKey: key)
        }
        return image
    }

    /// 保留目前這張＋最近 `keptSnapshotCount - 1` 張（依修改時間），其他掃掉。
    private static func prune(keepingKey key: String) {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey]
        ) else { return }
        let others = urls
            .filter { $0.deletingPathExtension().lastPathComponent != key }
            .sorted { a, b in
                let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return da > db
            }
        for url in others.dropFirst(max(0, keptSnapshotCount - 1)) {
            try? fm.removeItem(at: url)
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

        if style.styled {
            drawStyledPin(pin, in: cg, style: style)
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

    /// 1.17 B／C（0.75 倍的 B／C TravelPhotoPin）：不旋轉；面＝單點主題色／群集黃（B）或
    /// 主題淡色（C），白色 2.5pt 邊＋白尾巴，整顆一層柔影（CG shadow，不是偏移複製）。
    private static func drawStyledPin(_ pin: Pin, in cg: CGContext, style: PinStyle) {
        let side: CGFloat = 33
        let radius: CGFloat = 9
        let tailHeight: CGFloat = 7.5
        let tailWidth: CGFloat = 11
        let border: CGFloat = 2.5
        let faceRect = CGRect(x: -side / 2, y: -tailHeight - side + 1, width: side, height: side)

        // 白色外形（面＋尾巴）先畫、帶柔影
        cg.saveGState()
        cg.setShadow(offset: CGSize(width: 0, height: 2.5), blur: 5, color: UIColor.black.withAlphaComponent(0.22).cgColor)
        cg.setFillColor(UIColor.white.cgColor)
        cg.addPath(UIBezierPath(roundedRect: faceRect, cornerRadius: radius).cgPath)
        cg.fillPath()
        cg.move(to: CGPoint(x: -tailWidth / 2, y: -tailHeight))
        cg.addLine(to: .zero)
        cg.addLine(to: CGPoint(x: tailWidth / 2, y: -tailHeight))
        cg.closePath()
        cg.fillPath()
        cg.restoreGState()

        // 內面（白邊內縮）
        let inner = faceRect.insetBy(dx: border, dy: border)
        cg.setFillColor((pin.count > 1 ? style.fill : style.single).cgColor)
        cg.addPath(UIBezierPath(roundedRect: inner, cornerRadius: radius - border).cgPath)
        cg.fillPath()
        if pin.count > 1 {
            drawCount(pin.count, in: faceRect, color: style.ink, fontSize: 14)
        }
    }

    private static func drawCount(_ count: Int, in rect: CGRect, color: UIColor, fontSize: CGFloat) {
        let font = UIFont(name: "Fredoka-Bold", size: fontSize) ?? UIFont.systemFont(ofSize: fontSize, weight: .bold)
        let text = NSAttributedString(string: "\(count)", attributes: [.font: font, .foregroundColor: color])
        let textSize = text.size()
        text.draw(at: CGPoint(x: rect.midX - textSize.width / 2, y: rect.midY - textSize.height / 2))
    }
}
