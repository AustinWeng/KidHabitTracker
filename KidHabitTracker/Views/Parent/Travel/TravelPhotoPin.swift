import SwiftUI
import SwiftData

/// 1.15 旅行回憶：地圖上的「照片貼紙圖釘」（Map `Annotation` 內容，anchor .bottom）。
/// 44pt 照片縮圖、圓角 12、ink 2.5 邊、硬陰影、下方小三角尾巴、整顆旋 -3°。
/// 群集版（`count` 非 nil）：yellow 底＋Fredoka 數字，「N 個回憶」。
/// `scale` 給旅程局部圖（0.75）；縮放與旋轉都以尾巴尖端為軸，座標不跑。
struct TravelPhotoPin: View {
    let thumbnail: UIImage?
    let count: Int?
    var scale: CGFloat = 1

    @Environment(\.doodleTheme) private var theme
    /// 1.17 第 5 批（§2.3、§5.2）：B／C 不旋轉、沒有墨框與墨色硬陰影——
    /// B＝白色 3pt 貼紙邊＋藍柔影、C＝白色 2.5pt 邊＋中性柔影，尾巴同白色；
    /// 群集數字 B 黃底墨字、C 主題淡底＋主題字色。`.classic` 是 1.16 原樣。
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    static let faceSide: CGFloat = 44
    static let tailHeight: CGFloat = 10
    static let cornerRadius: CGFloat = 12

    init(thumbnail: UIImage?, count: Int? = nil, scale: CGFloat = 1) {
        self.thumbnail = thumbnail
        self.count = count
        self.scale = scale
    }

    var body: some View {
        Group {
            if visualStyle.isLegacyLook {
                VStack(spacing: -1) {
                    face
                        .frame(width: Self.faceSide, height: Self.faceSide)
                    TravelPinTail()
                        .fill(theme.ink)
                        .frame(width: 16, height: Self.tailHeight)
                }
                .rotationEffect(.degrees(-3), anchor: .bottom)
            } else {
                styledPin
            }
        }
        .scaleEffect(scale, anchor: .bottom)
        // 圖像型元件：44pt 固定面，Dynamic Type 封頂免得群集數字溢出。
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            count.map { String(localized: "\($0) 個回憶") } ?? String(localized: "回憶")
        )
    }

    // MARK: 1.17 B／C

    private var styledPin: some View {
        let candy = visualStyle == .candy
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        // 地圖底色雜，柔影要比卡片再重一點才分得出來（仍是柔影、不是實心複製）。
        let shadow: Color = candy
            ? Color(red: 40 / 255, green: 120 / 255, blue: 200 / 255).opacity(0.28)
            : Color(red: 43 / 255, green: 36 / 255, blue: 56 / 255).opacity(0.20)
        return VStack(spacing: -2) {
            ZStack {
                if let count {
                    shape.fill(candy ? tokens.yellow : tokens.tint)
                    Text("\(count)")
                        .font(.styleNumber(18))
                        .foregroundStyle(candy ? tokens.ink : tokens.text)
                } else if let thumbnail {
                    Image(uiImage: thumbnail)
                        .resizable()
                        .scaledToFill()
                        .frame(width: Self.faceSide, height: Self.faceSide)
                        .clipShape(shape)
                } else {
                    shape.fill(candy ? tokens.candy : tokens.tint)
                }
                shape.strokeBorder(Color.white, lineWidth: candy ? 3 : 2.5)
            }
            .frame(width: Self.faceSide, height: Self.faceSide)
            TravelPinTail()
                .fill(Color.white)
                .frame(width: 14, height: Self.tailHeight)
        }
        .compositingGroup()
        .shadow(color: shadow, radius: 4, x: 0, y: 3)
    }

    // MARK: 1.16 原樣

    private var face: some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        return ZStack {
            // 硬陰影
            shape.fill(theme.ink).offset(x: 2, y: 2)
            if let count {
                shape.fill(theme.yellow)
                Text("\(count)")
                    .font(.doodleDisplay(18))
                    .foregroundStyle(theme.ink)
            } else if let thumbnail {
                Image(uiImage: thumbnail)
                    .resizable()
                    .scaledToFill()
                    .frame(width: Self.faceSide, height: Self.faceSide)
                    .clipShape(shape)
            } else {
                shape.fill(theme.pink)
            }
            shape.stroke(theme.ink, lineWidth: 2.5)
        }
    }
}

/// 圖釘尾巴：下尖的等腰三角形。
struct TravelPinTail: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        p.closeSubpath()
        return p
    }
}

/// 綁定一個 TravelPlace 的單點圖釘：自己去載該地點第一張照片的縮圖
/// （TravelThumbnailCache，主 context 不碰 imageData）。
struct TravelPlacePin: View {
    let place: TravelPlace
    var scale: CGFloat = 1

    @Environment(\.modelContext) private var modelContext
    @State private var thumbnail: UIImage?

    /// body 不碰 `place.sortedPhotos`（每次重算都會 fault 整批 TravelPhoto 列）；
    /// 只在 task 裡算一次，地點改過（updatedAt）才重來。
    private var key: String {
        "\(place.id.uuidString)-\(Int(place.updatedAt.timeIntervalSince1970))"
    }

    var body: some View {
        TravelPhotoPin(thumbnail: thumbnail, count: nil, scale: scale)
            .task(id: key) {
                guard let photo = place.sortedPhotos.first else {
                    thumbnail = nil
                    return
                }
                let loaded = await TravelThumbnailLoader.load(
                    photoID: photo.id, updatedAt: photo.updatedAt, imageFetchedAt: photo.imageFetchedAt,
                    container: modelContext.container
                )
                guard !Task.isCancelled else { return }
                thumbnail = loaded
            }
    }
}
