import SwiftUI
import SwiftData

// MARK: - 旅行回憶：UI 端接 TravelThumbnailCache 的膠水（1.15）

/// 鐵則：主 context 的 TravelPhoto 物件從頭到尾不碰 `imageData`（externalStorage
/// blob）。縮圖走 TravelThumbnailCache（記憶體 → 磁碟 → 背景臨時 context 產生）；
/// 只有全螢幕看圖才用 `loadFullImage` 讀原檔，而且一樣在臨時 context。
enum TravelThumbnailLoader {

    /// 臨時 ModelContext（autosave 關）fetch 單筆 TravelPhoto → imageData。
    static let photoDataLoader: TravelThumbnailCache.PhotoDataLoader = { photoID, container in
        let context = ModelContext(container)
        context.autosaveEnabled = false
        var descriptor = FetchDescriptor<TravelPhoto>(predicate: #Predicate { $0.id == photoID })
        descriptor.fetchLimit = 1
        return (try? context.fetch(descriptor).first)?.imageData
    }

    /// 縮圖：記憶體快取命中直接回；否則背景查磁碟、沒有就產生並落快取。
    /// nil = 這張讀不到（照片已刪／沒 imageData）。
    static func load(photoID: UUID, updatedAt: Date, container: ModelContainer) async -> UIImage? {
        let key = TravelThumbnailCache.key(id: photoID, updatedAt: updatedAt)
        if TravelThumbnailCache.isKnownInMemory(key) {
            return TravelThumbnailCache.cachedInMemory(key)
        }
        return await Task.detached(priority: .utility) { () -> UIImage? in
            if let cached = TravelThumbnailCache.cachedOnDisk(key) {
                return cached
            }
            return TravelThumbnailCache.generate(
                photoID: photoID, key: key, container: container, loader: photoDataLoader
            )
        }.value
    }

    /// 全螢幕看圖才用：背景臨時 context 讀原檔解碼。
    static func loadFullImage(photoID: UUID, container: ModelContainer) async -> UIImage? {
        await Task.detached(priority: .userInitiated) { () -> UIImage? in
            photoDataLoader(photoID, container).flatMap { UIImage(data: $0) }
        }.value
    }
}

// MARK: - 縮圖 view

/// 一張 TravelPhoto 的縮圖格：快取命中或背景產生後才有圖，沒有時顯示佔位色。
/// 尺寸由呼叫端的 `.frame` 決定（內部是填滿的 Rectangle＋scaledToFill 圖）。
struct TravelPhotoThumbnail: View {
    let photoID: UUID?
    let updatedAt: Date?
    /// 佔位色；nil = theme.pink（設計稿 .thumb 的底色）。
    var placeholder: Color? = nil

    @Environment(\.doodleTheme) private var theme
    @Environment(\.modelContext) private var modelContext
    @State private var image: UIImage?

    private var key: String {
        guard let photoID else { return "" }
        return TravelThumbnailCache.key(id: photoID, updatedAt: updatedAt ?? .distantPast)
    }

    var body: some View {
        Rectangle()
            .fill(placeholder ?? theme.pink)
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                }
            }
            .clipped()
            .task(id: key) {
                guard let photoID else {
                    image = nil
                    return
                }
                let loaded = await TravelThumbnailLoader.load(
                    photoID: photoID,
                    updatedAt: updatedAt ?? .distantPast,
                    container: modelContext.container
                )
                guard !Task.isCancelled else { return }
                image = loaded
            }
    }
}
