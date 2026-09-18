import Foundation
import SwiftData

/// 1.15 旅行回憶：一趟家庭旅行（標題＋日期區間＋參與的小孩＋去過的地點）。
///
/// 儲存位置（1.16 PR1 起）：旅行三個 model（TravelTrip／TravelPlace／TravelPhoto）
/// 住在獨立的 SwiftData store `ModelConfiguration("Travel", cloudKitDatabase: .none)`
/// （見 ModelStoreLayout），**不走私有庫鏡射、也絕不進家庭公有快照** ——
/// SnapshotSchema／SnapshotMergeService 不認識這個 model。1.16 之後的雲端路徑
/// 是第二個 iCloud 容器的 CKShare 共享區域（TRAVEL_SHARE_1.16_SPEC.md），
/// 本 PR 不含同步引擎。
///
/// 跨 configuration 不能有關係：舊的 `family: Family?` 關係改為 `familyId`
/// （本機 Family.id 的值拷貝，可 nil）。刪家庭不會 cascade 到旅行——刪除路徑
/// 必須自行呼叫 `TravelStore.deleteAllTravelData(in:)`。
///
/// 產品鐵則：旅行是「家庭層級」的回憶，不是每個小孩各一份；不做手足比較／
/// 排行榜、不做收集進度／缺格；只讀使用者選的照片的 EXIF，不需要定位或
/// 相簿權限；座標與照片只存本機（1.16 起再加家庭共享區域）。
///
/// 欄位鐵則（沿用 CloudKit 慣例，未來 Codec 對映 CKRecord 也需要）：
/// 全欄位 optional 或帶 default、關係 optional。
@Model
final class TravelTrip {
    var id: UUID = UUID()
    /// 所屬家庭的本機 Family.id（值拷貝，不是關係）；nil = 尚未歸屬／舊資料。
    /// 一台裝置只有一個家庭，讀取端用 @Query 全部 TravelTrip 即可。
    var familyId: UUID?
    var title: String = ""
    /// 出發日（startOfDay）。
    var startDate: Date = Date()
    /// 回程日（startOfDay）；單日旅行＝startDate。init 保證 ≥ startDate。
    var endDate: Date = Date()
    var note: String = ""
    /// 參與旅行的小孩（UserProfile.id）逗號串。刻意不用關係：小孩 profile
    /// 被刪除時，旅行是全家的回憶、不該連帶消失；讀取端用
    /// `participantUUIDs` / `participantProfiles(from:)` 過濾掉已不存在的人。
    var participantIds: String = ""
    /// 封面照片（TravelPhoto.id）；nil = UI 自行取第一個地點的第一張。
    var coverPhotoId: UUID?
    var createdAt: Date = Date()
    /// 最後一次真正改動的時間 —— 只在內容真的變了才 bump。
    var updatedAt: Date = Date()

    /// 去過的地點。CloudKit 規則：to-many 一律 optional array；cascade 刪
    /// 旅行時連帶刪地點（地點再 cascade 刪照片）。
    @Relationship(deleteRule: .cascade, inverse: \TravelPlace.trip)
    var places: [TravelPlace]? = nil

    init(
        familyId: UUID?,
        title: String = "",
        startDate: Date = Date(),
        endDate: Date? = nil,
        note: String = "",
        participantIds: [UUID] = []
    ) {
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: startDate)
        let end = calendar.startOfDay(for: endDate ?? startDate)
        self.id = UUID()
        self.familyId = familyId
        self.title = title
        self.startDate = start
        self.endDate = max(start, end)
        self.note = note
        self.participantIds = TravelTrip.encodeParticipants(participantIds)
        self.coverPhotoId = nil
        self.createdAt = Date()
        self.updatedAt = Date()
    }

    // MARK: - 參與者 helper

    /// 解析 `participantIds`；非法片段直接略過（不炸）、重複去掉、保序。
    var participantUUIDs: [UUID] {
        TravelTrip.decodeParticipants(participantIds)
    }

    /// 覆寫參與者清單（去重、保序）。內容有變才 bump updatedAt。
    func setParticipants(_ ids: [UUID]) {
        let encoded = TravelTrip.encodeParticipants(ids)
        guard encoded != participantIds else { return }
        participantIds = encoded
        updatedAt = Date()
    }

    /// 從現有 profile 清單挑出仍存在的參與者（保 participantIds 的順序）；
    /// 已刪除的小孩自然被過濾掉。
    func participantProfiles(from profiles: [UserProfile]) -> [UserProfile] {
        let byId = Dictionary(profiles.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return participantUUIDs.compactMap { byId[$0] }
    }

    static func encodeParticipants(_ ids: [UUID]) -> String {
        var seen = Set<UUID>()
        return ids
            .filter { seen.insert($0).inserted }
            .map(\.uuidString)
            .joined(separator: ",")
    }

    static func decodeParticipants(_ raw: String) -> [UUID] {
        var seen = Set<UUID>()
        return raw
            .split(separator: ",")
            .compactMap { UUID(uuidString: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            .filter { seen.insert($0).inserted }
    }

    // MARK: - 地點視圖

    /// 地點依 visitedAt → sortOrder → id 排序（三鍵全定，順序穩定）。
    var sortedPlaces: [TravelPlace] {
        (places ?? []).sorted { a, b in
            if a.visitedAt != b.visitedAt { return a.visitedAt < b.visitedAt }
            if a.sortOrder != b.sortOrder { return a.sortOrder < b.sortOrder }
            return a.id.uuidString < b.id.uuidString
        }
    }

    var placeCount: Int { places?.count ?? 0 }

    /// 每趟旅行的照片軟上限：每張 ≈ 0.3–0.6 MB（1.16 起進家庭共享區域的 CKAsset），
    /// 100 張 ≈ 30–60 MB；到上限時 UI 用正向口吻提示「這趟已經很豐富了」，
    /// 不做進度條／百分比（產品鐵則）。
    static let maxPhotosPerTrip = 100

    /// 這趟旅行所有地點的照片總數（只數列、不碰 imageData）。
    var photoCount: Int {
        (places ?? []).reduce(0) { $0 + ($1.photos?.count ?? 0) }
    }

    /// 去過的國家（ISO 3166-1 alpha-2），依造訪順序去重、略過空字串。
    var countryCodes: [String] {
        var seen = Set<String>()
        return sortedPlaces
            .map(\.countryCode)
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}
