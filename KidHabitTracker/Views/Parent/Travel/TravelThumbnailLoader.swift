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
    /// nil = 這張讀不到（照片已刪／沒 imageData／asset 還沒從家庭共享下載）。
    /// `imageFetchedAt` 為 nil（bytes 還沒到，或 1.16 前的舊照片尚未回填）時不寫
    /// 「讀不到」標記——下載完成後 key 換新、畫面自然重做。
    /// 可視縮圖用 `.userInitiated`（系統忙時不延遲數百 ms）；真的要開 blob 產生的
    /// 路徑過 `TravelThumbnailGate`（同時最多 4 個臨時 context 打同一個 store）。
    static func load(photoID: UUID, updatedAt: Date, imageFetchedAt: Date?, container: ModelContainer) async -> UIImage? {
        let key = TravelThumbnailCache.key(id: photoID, updatedAt: updatedAt, imageFetchedAt: imageFetchedAt)
        if TravelThumbnailCache.isKnownInMemory(key) {
            return TravelThumbnailCache.cachedInMemory(key)
        }
        let markMissing = imageFetchedAt != nil
        return await Task.detached(priority: .userInitiated) { () -> UIImage? in
            if let cached = TravelThumbnailCache.cachedOnDisk(key) {
                return cached
            }
            return await TravelThumbnailGate.shared.run {
                TravelThumbnailCache.generate(
                    photoID: photoID, key: key, container: container, loader: photoDataLoader, markMissing: markMissing
                )
            }
        }.value
    }

    /// 全螢幕看圖才用：背景臨時 context 讀原檔解碼。`preparingForDisplay()` 把
    /// 1600px JPEG 的實際解碼留在背景，不在主執行緒第一次繪製時掉幀。
    static func loadFullImage(photoID: UUID, container: ModelContainer) async -> UIImage? {
        await Task.detached(priority: .userInitiated) { () -> UIImage? in
            photoDataLoader(photoID, container)
                .flatMap { UIImage(data: $0) }
                .flatMap { $0.preparingForDisplay() ?? $0 }
        }.value
    }
}

// MARK: - 併發閘門

/// 冷快取時 TripDetail（5 地點 × 5 縮圖）＋局部地圖圖釘會同時開 25–30 個
/// 臨時 ModelContext 讀 blob：這個小閘門把「真的要產生」的工作限制在
/// `limit` 個同時進行，其餘排隊（記憶體／磁碟命中不經過這裡）。
actor TravelThumbnailGate {
    static let shared = TravelThumbnailGate(limit: 4)

    private let limit: Int
    private var active = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) {
        self.limit = max(1, limit)
    }

    func run<T: Sendable>(_ work: @escaping @Sendable () async -> T) async -> T {
        await acquire()
        let result = await work()
        release()
        return result
    }

    private func acquire() async {
        if active < limit {
            active += 1
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    private func release() {
        if !waiters.isEmpty {
            // 名額直接交給下一位（active 不減）。
            waiters.removeFirst().resume()
        } else {
            active -= 1
        }
    }
}

// MARK: - 縮圖 view

/// 一張 TravelPhoto 的縮圖格：快取命中或背景產生後才有圖，沒有時顯示佔位色。
/// 尺寸由呼叫端的 `.frame` 決定（內部是填滿的 Rectangle＋scaledToFill 圖）。
struct TravelPhotoThumbnail: View {
    let photoID: UUID?
    let updatedAt: Date?
    /// 1.16：imageData 落地時間（nil = 家庭共享還沒下載 asset）；併進 key，下載完成
    /// 後 .task(id:) 重跑。
    let imageFetchedAt: Date?
    /// 佔位色；nil = theme.pink（設計稿 .thumb 的底色）。
    var placeholder: Color? = nil

    @Environment(\.doodleTheme) private var theme
    @Environment(\.modelContext) private var modelContext
    @State private var image: UIImage?

    private var key: String {
        guard let photoID else { return "" }
        return TravelThumbnailCache.key(id: photoID, updatedAt: updatedAt ?? .distantPast, imageFetchedAt: imageFetchedAt)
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
                    imageFetchedAt: imageFetchedAt,
                    container: modelContext.container
                )
                guard !Task.isCancelled else { return }
                image = loaded
            }
    }
}
