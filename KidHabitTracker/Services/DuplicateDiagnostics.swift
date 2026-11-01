import Foundation

/// 1.17.4 低風險組 L1：重複家庭資料的**診斷列**（只讀不寫）。
///
/// 用途：在合併工具（實作者 A 的 `DuplicateFamilyDetector`／合併卡）上線前，先讓 TestFlight 使用者
/// 在「設定 → iCloud 同步 → 同步診斷」與同步實驗室看到這台有幾份家庭資料、哪些小孩有重複，
/// 以驗證設計假設 1（事故裝置上的多份同一個小孩是同一個 id）。
///
/// 刻意不和 `DuplicateFamilyDetector` 同名、也不共用：A 的偵測器負責合併群組與保留誰，
/// 這裡只數數字給人看，兩者規則可以各自演進。
///
/// 定義（全部只看列內容，各台算出同一個答案）：
/// - `familyCount`：store 裡 `Family` 的列數（含沒有任何成員的空殼）。
/// - `childrenWithSameId`：角色是小孩、同一個 `UserProfile.id` 出現兩列以上（可跨 Family）→ (id, 列數)。
/// - `childrenWithSameName`：角色是小孩、名字相同（去頭尾空白、不分大小寫）但 **id 不同** 的有兩個以上
///   → (名字, 不同 id 的個數)。同 id 的多列只算一個 id，所以單純「同 id 重複」不會再算進同名。
///   名字是空字串的不算。
/// - 家長列不列入（家長多一個名字是加入流程的副作用，另案處理）。
enum DuplicateDiagnostics {

    /// 一列小孩的最小資訊；和 SwiftData 脫鉤，方便純函式測試。
    struct ChildRow: Equatable {
        var familyId: UUID
        var childId: UUID
        var name: String
        var hasPhoto: Bool

        init(familyId: UUID, childId: UUID, name: String, hasPhoto: Bool = false) {
            self.familyId = familyId
            self.childId = childId
            self.name = name
            self.hasPhoto = hasPhoto
        }
    }

    struct IdCount: Equatable {
        var id: UUID
        var count: Int
    }

    struct NameCount: Equatable {
        var name: String
        var count: Int
    }

    struct Summary: Equatable {
        var familyCount: Int
        /// 依列數由多到少、再依 id 字串排序（決定性）。
        var childrenWithSameId: [IdCount]
        /// 依個數由多到少、再依名字排序（決定性）。
        var childrenWithSameName: [NameCount]

        var hasChildDuplicates: Bool { !childrenWithSameId.isEmpty || !childrenWithSameName.isEmpty }

        /// 「M 位小孩有重複」的 M：牽涉到任何一種重複的**不同 id** 個數。
        var duplicatedChildCount: Int { duplicatedChildIds.count }

        /// 「id 相同 K 份」的 K：所有同 id 群組的列數加總（Joseph 三列 → 3）。
        var sameIdCopyCount: Int { childrenWithSameId.reduce(0) { $0 + $1.count } }

        /// 「名字相同 J 位」的 J：所有同名群組裡不同 id 的個數加總。
        var sameNameChildCount: Int { childrenWithSameName.reduce(0) { $0 + $1.count } }

        /// 牽涉到任何一種重複的不同 id（`summary(familyCount:rows:)` 填）。
        var duplicatedChildIds: Set<UUID>

        init(familyCount: Int, childrenWithSameId: [IdCount], childrenWithSameName: [NameCount],
             duplicatedChildIds: Set<UUID> = []) {
            self.familyCount = familyCount
            self.childrenWithSameId = childrenWithSameId
            self.childrenWithSameName = childrenWithSameName
            self.duplicatedChildIds = duplicatedChildIds
        }
    }

    // MARK: - 統計

    /// 從 store 的 `Family` 列取小孩（經 `Family.profiles`，沒有掛在任何 Family 底下的列不算）。
    static func summary(families: [Family]) -> Summary {
        summary(familyCount: families.count, rows: rows(families: families))
    }

    static func rows(families: [Family]) -> [ChildRow] {
        families.flatMap { family in
            (family.profiles ?? [])
                .filter { $0.role == .child }
                .map { ChildRow(familyId: family.id, childId: $0.id, name: $0.name,
                                hasPhoto: $0.avatarImageData != nil) }
        }
    }

    static func summary(familyCount: Int, rows: [ChildRow]) -> Summary {
        // 同 id
        var rowsById: [UUID: Int] = [:]
        for row in rows { rowsById[row.childId, default: 0] += 1 }
        let sameId = rowsById
            .filter { $0.value > 1 }
            .map { IdCount(id: $0.key, count: $0.value) }
            .sorted { lhs, rhs in
                lhs.count != rhs.count ? lhs.count > rhs.count : lhs.id.uuidString < rhs.id.uuidString
            }

        // 同名不同 id：名字正規化後收集不同的 id；顯示用的名字取正規化群組裡字典序最小的原名（去頭尾空白）。
        var idsByName: [String: Set<UUID>] = [:]
        var displayName: [String: String] = [:]
        for row in rows {
            let trimmed = row.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = normalizedName(trimmed)
            idsByName[key, default: []].insert(row.childId)
            if let existing = displayName[key] {
                if trimmed < existing { displayName[key] = trimmed }
            } else {
                displayName[key] = trimmed
            }
        }
        let sameNameGroups = idsByName.filter { $0.value.count > 1 }
        let sameName = sameNameGroups
            .map { NameCount(name: displayName[$0.key] ?? $0.key, count: $0.value.count) }
            .sorted { lhs, rhs in
                lhs.count != rhs.count ? lhs.count > rhs.count : lhs.name < rhs.name
            }

        var involved = Set(sameId.map(\.id))
        for ids in sameNameGroups.values { involved.formUnion(ids) }

        return Summary(familyCount: familyCount, childrenWithSameId: sameId,
                       childrenWithSameName: sameName, duplicatedChildIds: involved)
    }

    static func normalizedName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
    }

    // MARK: - 文案（三語，Localizable.xcstrings 檔尾）

    /// 有重複（或家庭資料超過一份）時的那一行。
    static let summaryLineKey = "這台有 %lld 份家庭資料；%lld 位小孩有重複（id 相同 %lld 份、名字相同 %lld 位）"
    static let noDuplicatesKey = "沒有重複的家庭資料"

    /// 設定頁診斷與同步實驗室共用的一行。只有一份（或沒有）家庭資料、而且沒有任何小孩重複時
    /// 顯示「沒有重複的家庭資料」；家庭資料超過一份時即使小孩沒有重複也照實寫出份數（M、K、J 為 0）。
    static func displayLine(_ summary: Summary) -> String {
        if !summary.hasChildDuplicates && summary.familyCount <= 1 {
            return String(localized: "沒有重複的家庭資料")
        }
        return String(localized: "這台有 \(summary.familyCount) 份家庭資料；\(summary.duplicatedChildCount) 位小孩有重複（id 相同 \(summary.sameIdCopyCount) 份、名字相同 \(summary.sameNameChildCount) 位）")
    }

    // MARK: - 同步實驗室的診斷 token（不翻譯；不含名字、家庭代碼、Apple ID）

    /// 每個同 id 群組一行：`dupId=<id 前 8 碼> rows=<列數> families=<分屬幾個 Family> photos=<有照片的列數>`。
    /// 用來確認設計假設 1（三份是同一個 id、只有原列有照片）。同名不同 id 的群組只給個數：
    /// `dupName ids=<不同 id 數>`（名字不出現在 token 裡）。
    static func labTokens(familyCount: Int, rows: [ChildRow]) -> [String] {
        let summary = summary(familyCount: familyCount, rows: rows)
        var lines = ["families=\(familyCount) childRows=\(rows.count)"]
        for group in summary.childrenWithSameId {
            let groupRows = rows.filter { $0.childId == group.id }
            let familyIds = Set(groupRows.map(\.familyId))
            let photos = groupRows.filter(\.hasPhoto).count
            lines.append("dupId=\(group.id.uuidString.prefix(8)) rows=\(group.count) families=\(familyIds.count) photos=\(photos)")
        }
        for group in summary.childrenWithSameName {
            lines.append("dupName ids=\(group.count)")
        }
        return lines
    }
}
