import Foundation

// MARK: - 旅行回憶家庭共享：差異與套用規則（1.16 PR2，純函數）
//
// push：本機快照 ＋ pushedStamps → 要 upsert 的（updatedAt > stamp、或沒有 stamp）
//       與要 delete 的（stamps 有、本機沒有；加上前幾輪沒刪成的 pendingDeletes）。
// pull：遠端記錄 ＋ 遠端刪除 → 套用計畫。規則（TRAVEL_SHARE_1.16_SPEC 決策 6）：
//       刪除永遠贏；upsert 以 updatedAt 新者贏（相等留本機）；schemaVersion 更高
//       則忽略（不刪本機、不回推）；照片記錄先只建 metadata，有 asset 且本機還沒
//       下載的排進 assetDownloads。
// 時鐘比較留 1 ms 容差：Date 經 SQLite／JSON 往返可能差最後一個 bit，不能因此
// 誤判「本機較新」而每輪重推。

/// 本機 Travel store 的快照（ModelActor 讀出；不含 imageData）。
struct TravelShareLocalSnapshot: Sendable, Equatable {
    var trips: [TravelTripDTO] = []
    var places: [TravelPlaceDTO] = []
    var photos: [TravelPhotoDTO] = []

    /// 依 trips → places → photos 排（Reference 目標先存）。
    var all: [TravelShareRecordDTO] {
        trips.map { .trip($0) } + places.map { .place($0) } + photos.map { .photo($0) }
    }

    var byID: [String: TravelShareRecordDTO] {
        Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }
}

struct TravelSharePushPlan: Sendable, Equatable {
    /// trips → places → photos。
    var upserts: [TravelShareRecordDTO] = []
    var deletes: [TravelShareDeletion] = []

    var isEmpty: Bool { upserts.isEmpty && deletes.isEmpty }
}

struct TravelSharePullPlan: Sendable, Equatable {
    /// trips → places → photos。
    var upserts: [TravelShareRecordDTO] = []
    var deletes: [TravelShareDeletion] = []
    /// schemaVersion 比本版高、被忽略的記錄 id（UI 提示「需要更新 App」）。
    var ignoredNewerSchema: [String] = []
    /// 要下載 asset 的照片 id（記錄有 image、本機尚未下載）。
    var assetDownloads: [String] = []
    /// 遠端與本機 updatedAt 相等（容差內）的記錄 id：兩邊已同步，引擎直接 markPushed，
    /// 不套用也不回推（重裝／換 zone／state 檔損毀後不會把整本相簿再傳一次）。
    var inSync: [TravelShareRecordDTO] = []

    var isEmpty: Bool {
        upserts.isEmpty && deletes.isEmpty && assetDownloads.isEmpty
    }
}

/// serverRecordChanged 的仲裁結果。
enum TravelShareConflictVerdict: Sendable, Equatable {
    /// server 較新 → 套用 server 版本到本機、stamp 對齊 server。
    case applyServer
    /// 本機較新（或同時）→ 以本機覆寫 server（記錄粒度 LWW）。
    case overwriteServer
    /// server 由更新的 App 寫出 → 不動兩邊。
    case ignoreNewerSchema
    /// updatedAt 容差內相等（沒有 change tag 的重推撞到自己的舊版）→ 只對齊 stamp、不覆寫。
    case alreadyInSync
}

enum TravelShareDiff {

    /// 時鐘比較容差（秒）。
    static let clockTolerance: TimeInterval = 0.001

    /// `a` 是否明顯比 `b` 新（超過容差）。
    static func isNewer(_ a: Date, than b: Date) -> Bool {
        a.timeIntervalSince(b) > clockTolerance
    }

    // MARK: push

    static func pushPlan(local: TravelShareLocalSnapshot, state: TravelShareState) -> TravelSharePushPlan {
        var plan = TravelSharePushPlan()
        var localIDs = Set<String>()
        for record in local.all {
            localIDs.insert(record.id)
            // 從雲端拉下來、asset 還沒下載完的照片（本機沒有 bytes、雲端有）：先不推，
            // 否則會把 hasImage=false 推上去、之後新加入的裝置永遠不下載這張。
            if case .photo(let photo) = record, !photo.hasImage, state.pushedStamps[record.id] != nil {
                continue
            }
            if let stamp = state.pushedStamps[record.id] {
                if isNewer(record.updatedAt, than: stamp) {
                    plan.upserts.append(record)
                }
            } else {
                plan.upserts.append(record)
            }
        }
        // stamps 有、本機沒有 → 本機刪了；型別從 recordTypes 查（查不到留空，刪除只需 id）。
        var deletes: [String: String] = state.pendingDeletes
        for (id, _) in state.pushedStamps where !localIDs.contains(id) {
            deletes[id] = state.recordTypes[id] ?? deletes[id] ?? ""
        }
        // 本機又出現了（重生）就不刪。
        plan.deletes = deletes
            .filter { !localIDs.contains($0.key) }
            .map { TravelShareDeletion(id: $0.key, recordType: $0.value) }
            .sorted { $0.id < $1.id }
        return plan
    }

    // MARK: pull

    static func pullPlan(
        local: TravelShareLocalSnapshot,
        remote records: [TravelShareRecordDTO],
        deletions: [TravelShareDeletion],
        schemaVersion: Int = TravelShareSchema.version
    ) -> TravelSharePullPlan {
        var plan = TravelSharePullPlan()
        let deletedIDs = Set(deletions.map(\.id))
        let localByID = local.byID
        var trips: [TravelShareRecordDTO] = []
        var places: [TravelShareRecordDTO] = []
        var photos: [TravelShareRecordDTO] = []

        for record in records {
            // 1. 刪除永遠贏（同批同時有 upsert 與 delete → 只刪）。
            if deletedIDs.contains(record.id) { continue }
            // 2. 版本閘門：更新的 App 寫的 → 忽略、不刪本機、不回推。
            if record.schemaVersion > schemaVersion {
                plan.ignoredNewerSchema.append(record.id)
                continue
            }
            // 3. 照片 asset：記錄有照片、本機還沒下載 → 排隊（與 upsert 決定無關）。
            if case .photo(let remotePhoto) = record, remotePhoto.hasImage {
                let localHasImage: Bool
                if case .photo(let localPhoto)? = localByID[record.id] {
                    localHasImage = localPhoto.hasImage
                } else {
                    localHasImage = false
                }
                if !localHasImage { plan.assetDownloads.append(record.id) }
            }
            // 4. upsert：本機沒有 → 套用；有 → 遠端明顯較新才套用（相等＝已同步，
            //    記進 inSync；本機較新 → 留本機，push 時衝突仲裁）。
            if let existing = localByID[record.id], !isNewer(record.updatedAt, than: existing.updatedAt) {
                if !isNewer(existing.updatedAt, than: record.updatedAt) {
                    plan.inSync.append(record)
                }
                continue
            }
            switch record {
            case .trip: trips.append(record)
            case .place: places.append(record)
            case .photo: photos.append(record)
            }
        }
        plan.upserts = trips + places + photos
        plan.deletes = deletions
        return plan
    }

    /// nil token 全量抓完後：state 記得推過（pushedStamps）、完整清單裡卻沒有的 id
    /// ＝這段期間被遠端刪掉（伺服器不會回放 token 失效前的刪除）。只在 token 為 nil
    /// 且 moreComing=false 抓完時呼叫；沒 stamp 的本機新記錄不在此列（它們該推上去）。
    static func fullFetchDeletions(state: TravelShareState, remote records: [TravelShareRecordDTO]) -> [TravelShareDeletion] {
        let remoteIDs = Set(records.map(\.id))
        return state.pushedStamps.keys
            .filter { !remoteIDs.contains($0) }
            .sorted()
            .map { TravelShareDeletion(id: $0, recordType: state.recordTypes[$0] ?? "") }
    }

    /// 待上傳「張數」＝照片記錄數（UI 顯示「第 k／n 張」，旅行／地點不算張）。
    static func photoCount(_ records: [TravelShareRecordDTO]) -> Int {
        records.reduce(0) { count, record in
            if case .photo = record { return count + 1 }
            return count
        }
    }

    // MARK: 衝突仲裁

    static func arbitrate(
        local: TravelShareRecordDTO,
        server: TravelShareRecordDTO,
        schemaVersion: Int = TravelShareSchema.version
    ) -> TravelShareConflictVerdict {
        if server.schemaVersion > schemaVersion { return .ignoreNewerSchema }
        if isNewer(server.updatedAt, than: local.updatedAt) { return .applyServer }
        if isNewer(local.updatedAt, than: server.updatedAt) { return .overwriteServer }
        return .alreadyInSync
    }

    // MARK: 分批

    /// 上傳分批：trips／places 每批 `recordBatch` 筆；照片（帶 asset）每批 `photoBatch` 張。
    static func batches(
        _ records: [TravelShareRecordDTO],
        recordBatch: Int = 200,
        photoBatch: Int = 10
    ) -> [[TravelShareRecordDTO]] {
        var result: [[TravelShareRecordDTO]] = []
        let metadata = records.filter { if case .photo = $0 { return false } else { return true } }
        let photos = records.filter { if case .photo = $0 { return true } else { return false } }
        result += stride(from: 0, to: metadata.count, by: max(1, recordBatch)).map {
            Array(metadata[$0..<min($0 + recordBatch, metadata.count)])
        }
        result += stride(from: 0, to: photos.count, by: max(1, photoBatch)).map {
            Array(photos[$0..<min($0 + photoBatch, photos.count)])
        }
        return result
    }
}
