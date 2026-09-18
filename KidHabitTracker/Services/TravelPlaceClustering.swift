import Foundation

// MARK: - 旅行回憶：照片 → 地點聚類（1.15，純函數）

/// 把一批照片（座標＋當地日期）歸成「地點」候選，UI 再讓家長改名／合併。
///
/// 規則：同一「當地日期」且彼此距離 ≤ `maxDistanceMeters`（預設 2 km）的照片
/// 屬同一地點——用 single-linkage（有一張在範圍內就連起來），所以沿著一條街
/// 邊走邊拍會自然連成「這一區」；跨日就算同一座標也分開（隔天再去＝另一筆）。
/// 沒座標的照片不猜，另外列在 `unlocated` 讓使用者手動放。
///
/// 距離用 haversine 純函數（不依賴 CLLocation，測試不需要 CoreLocation）；
/// 質心取算術平均，2 km 尺度下誤差可忽略（不處理跨 ±180° 經線的情況）。
enum TravelPlaceClustering {

    struct Item: Sendable, Equatable {
        var id: UUID
        /// nil＝沒座標（進 unlocated）。
        var latitude: Double?
        var longitude: Double?
        /// "yyyy-MM-dd"（TravelPhotoMetadata.localDateString）；nil 的照片彼此同組。
        var localDate: String?

        init(id: UUID, latitude: Double?, longitude: Double?, localDate: String?) {
            self.id = id
            self.latitude = latitude
            self.longitude = longitude
            self.localDate = localDate
        }

        var hasCoordinate: Bool { latitude != nil && longitude != nil }
    }

    struct Cluster: Sendable, Equatable {
        var centroidLatitude: Double
        var centroidLongitude: Double
        var localDate: String?
        /// 依輸入順序保留（UI 通常先按拍攝時間排好再丟進來）。
        var itemIds: [UUID]
    }

    struct Result: Sendable, Equatable {
        /// 依（當地日期、第一張照片在輸入裡的位置）排序，穩定可測。
        var clusters: [Cluster]
        /// 沒座標的照片 id（依輸入順序）。
        var unlocated: [UUID]
    }

    /// 地球平均半徑（公尺），haversine 用。
    static let earthRadiusMeters = 6_371_000.0

    /// 主入口：同日＋距離 ≤ maxDistanceMeters 的照片歸成一個地點。
    static func cluster(_ items: [Item], maxDistanceMeters: Double = 2_000) -> Result {
        var unlocated: [UUID] = []
        // 有座標的照片：記住原始 index 讓輸出穩定。
        var located: [(index: Int, item: Item, lat: Double, lon: Double)] = []
        for (index, item) in items.enumerated() {
            if let lat = item.latitude, let lon = item.longitude {
                located.append((index, item, lat, lon))
            } else {
                unlocated.append(item.id)
            }
        }
        guard !located.isEmpty else { return Result(clusters: [], unlocated: unlocated) }

        // 先按當地日期分組（nil 自成一組），組內 union-find 做 single-linkage。
        var groups: [String?: [Int]] = [:]     // localDate → located 陣列的 index
        var groupOrder: [String?] = []
        for (i, entry) in located.enumerated() {
            let key = entry.item.localDate
            if groups[key] == nil { groupOrder.append(key) }
            groups[key, default: []].append(i)
        }

        var clusters: [Cluster] = []
        for key in groupOrder {
            let members = groups[key] ?? []
            var parent = Array(0..<members.count)
            func find(_ x: Int) -> Int {
                var x = x
                while parent[x] != x {
                    parent[x] = parent[parent[x]]
                    x = parent[x]
                }
                return x
            }
            func union(_ a: Int, _ b: Int) {
                let ra = find(a), rb = find(b)
                if ra != rb { parent[max(ra, rb)] = min(ra, rb) }
            }
            for a in 0..<members.count {
                for b in (a + 1)..<members.count {
                    let ea = located[members[a]], eb = located[members[b]]
                    if distanceMeters(lat1: ea.lat, lon1: ea.lon, lat2: eb.lat, lon2: eb.lon) <= maxDistanceMeters {
                        union(a, b)
                    }
                }
            }
            // 依 root 收集（root 是組內最小 index → 保持輸入順序）。
            var buckets: [Int: [Int]] = [:]
            var rootOrder: [Int] = []
            for a in 0..<members.count {
                let r = find(a)
                if buckets[r] == nil { rootOrder.append(r) }
                buckets[r, default: []].append(members[a])
            }
            for r in rootOrder {
                let idxs = buckets[r] ?? []
                let lat = idxs.map { located[$0].lat }.reduce(0, +) / Double(idxs.count)
                let lon = idxs.map { located[$0].lon }.reduce(0, +) / Double(idxs.count)
                clusters.append(Cluster(
                    centroidLatitude: lat,
                    centroidLongitude: lon,
                    localDate: key,
                    itemIds: idxs.map { located[$0].item.id }
                ))
            }
        }

        // 排序：有日期的按日期字串（yyyy-MM-dd 可直接比），nil 排最後；同日按第一張的輸入位置。
        // 公開純函數：同一個 id 傳兩次不該 trap，先出現的為準。
        let firstIndex: [UUID: Int] = Dictionary(located.map { ($0.item.id, $0.index) }, uniquingKeysWith: { first, _ in first })
        clusters.sort { a, b in
            switch (a.localDate, b.localDate) {
            case let (da?, db?) where da != db: return da < db
            case (nil, .some): return false
            case (.some, nil): return true
            default:
                let ia = a.itemIds.first.flatMap { firstIndex[$0] } ?? .max
                let ib = b.itemIds.first.flatMap { firstIndex[$0] } ?? .max
                return ia < ib
            }
        }
        return Result(clusters: clusters, unlocated: unlocated)
    }

    /// 地圖縮放時合併圖釘：把點按 `cellDegrees` 的經緯網格分格，每格回一個質心。
    /// 純函數；輸出依格子（緯度列、經度欄）排序，穩定可測。
    static func gridClusters(
        points: [(id: UUID, lat: Double, lon: Double)],
        cellDegrees: Double
    ) -> [(lat: Double, lon: Double, ids: [UUID])] {
        guard cellDegrees > 0 else {
            return points.map { (lat: $0.lat, lon: $0.lon, ids: [$0.id]) }
        }
        struct CellKey: Hashable { let row: Int; let col: Int }
        var cells: [CellKey: (latSum: Double, lonSum: Double, ids: [UUID])] = [:]
        for p in points {
            let key = CellKey(row: Int((p.lat / cellDegrees).rounded(.down)),
                              col: Int((p.lon / cellDegrees).rounded(.down)))
            var cell = cells[key] ?? (0, 0, [])
            cell.latSum += p.lat
            cell.lonSum += p.lon
            cell.ids.append(p.id)
            cells[key] = cell
        }
        return cells
            .sorted { ($0.key.row, $0.key.col) < ($1.key.row, $1.key.col) }
            .map { _, cell in
                let n = Double(cell.ids.count)
                return (lat: cell.latSum / n, lon: cell.lonSum / n, ids: cell.ids)
            }
    }

    /// Haversine 大圓距離（公尺）。
    static func distanceMeters(lat1: Double, lon1: Double, lat2: Double, lon2: Double) -> Double {
        let φ1 = lat1 * .pi / 180, φ2 = lat2 * .pi / 180
        let dφ = (lat2 - lat1) * .pi / 180
        let dλ = (lon2 - lon1) * .pi / 180
        let a = sin(dφ / 2) * sin(dφ / 2) + cos(φ1) * cos(φ2) * sin(dλ / 2) * sin(dλ / 2)
        let c = 2 * atan2(sqrt(a), sqrt(max(0, 1 - a)))
        return earthRadiusMeters * c
    }
}
