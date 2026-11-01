import Foundation
import SwiftData

// MARK: - 1.17.4 第 2 項：同一個 Apple ID 用代碼加入時不建第二個 Family（DESIGN_dup_children_guard.md 第 2 節）
//
// 同一個 Apple ID 的第二台在 store 還空著時用代碼加入：`OnboardingView.joinFamily` 新建一個 Family（＋家長、每個
// 小孩一列），私有庫鏡射稍後再把原本的 Family 帶進來 → 同一個家庭兩份、同 id 的小孩兩列、家長多一個名字。
//
//   查代碼（lookupFamilyForJoin：快照＋記錄建立者和這台的 Apple ID 關係）
//     │
//     ├─ 同一個 Apple ID、這台 iCloud 同步開著且主 store 以鏡射開起來 ─► 不加入：記下 PendingSameAppleIDJoin、進等待頁
//     │      └─ ContentView 看到 families 由空變非空 ─► resolveIfArrived：小孩 id 有交集 → 寫代碼、角色清成 unknown
//     │                                                                 （同設定頁「重新連結原本的家庭」）
//     ├─ 同一個 Apple ID、iCloud 同步關著（沒有鏡射）──────────────► 照舊加入，加一句「之後不要打開『啟用 iCloud 同步』」
//     └─ 不同 Apple ID／拿不到 ─────────────────────────────────────► 照舊加入（fail-open，現況）
//
// 按［加入家庭］時 `joinFamily` 第一行再數一次 store 裡的 Family：查詢之後鏡射先到了就不建，改走同一個接上。
// 只動這台的加入流程與本機狀態；雲端、schema、快照一個位元都不變。只寫代碼、不產生新代碼（`generateFamilyCode`）。

/// 查代碼之後要怎麼做。
enum SameAppleIDJoinDecision: Equatable, Sendable {
    /// 照舊加入（不同 Apple ID，或拿不到關係＝fail-open）。
    case join
    /// 同一個 Apple ID、這台沒有鏡射：照舊加入，加一句警告。
    case joinWithWarning
    /// 同一個 Apple ID、鏡射開著：不加入，等 iCloud 把家庭帶過來。
    case waitForMirror
}

enum SameAppleIDJoinPolicy {
    /// 決策表（純函式）：
    ///
    /// | 關係 | 這台 iCloud 同步（開關開，且主 store 以鏡射開起來） | 結果 |
    /// |---|---|---|
    /// | 同一個 Apple ID | 開 | `.waitForMirror` |
    /// | 同一個 Apple ID | 關 | `.joinWithWarning` |
    /// | 不同 Apple ID | — | `.join` |
    /// | 拿不到 | — | `.join`（fail-open） |
    static func decide(relation: AppleIDRelation, iCloudSyncEnabled: Bool,
                       mirroringActive: Bool) -> SameAppleIDJoinDecision {
        switch relation {
        case .sameAsCreator:
            return iCloudSyncEnabled && mirroringActive ? .waitForMirror : .joinWithWarning
        case .differentFromCreator, .unknown:
            return .join
        }
    }

    /// 這台的 iCloud 同步開關與主 store 這次是不是以鏡射開起來（`ICloudImportGate.mirroringActiveKey`）。
    static func decide(relation: AppleIDRelation, defaults: UserDefaults = .standard) -> SameAppleIDJoinDecision {
        decide(relation: relation,
               iCloudSyncEnabled: defaults.object(forKey: TravelShareSettings.iCloudSyncKey) as? Bool ?? true,
               mirroringActive: defaults.bool(forKey: ICloudImportGate.mirroringActiveKey))
    }
}

/// 等 iCloud 帶家庭過來的本機狀態（UserDefaults `PendingSameAppleIDJoin`，不鏡射、不上傳）。
struct PendingSameAppleIDJoin: Codable, Equatable, Sendable {
    static let key = "PendingSameAppleIDJoin"

    /// 查到的家庭代碼（已正規化：大寫、去空白）。
    var code: String
    var familyName: String
    /// 查到的快照裡的小孩 id（接上前比對「是不是同一個家庭」）。
    var childIds: [UUID]
    var at: Date
    /// 1.17.4 審查 P3-10：鏡射帶來的是另一個家庭（`notRelated`）的時間。畫面換頁之後，等待頁（或設定頁「家庭代碼
    /// 遺失」卡）用 `SameAppleIDJoin.pendingNotice` 把原因講出來。optional：之前存的 JSON 沒有這一欄照樣解得開。
    var unrelatedArrivedAt: Date?

    init(code: String, snapshot: FamilySnapshotData, at: Date = Date()) {
        self.code = code
        self.familyName = snapshot.familyName
        self.childIds = snapshot.children.compactMap(\.id)
        self.at = at
    }

    static func load(in defaults: UserDefaults = .standard) -> PendingSameAppleIDJoin? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(PendingSameAppleIDJoin.self, from: data)
    }

    func save(in defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.key)
    }

    static func clear(in defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key)
    }
}

@MainActor
enum SameAppleIDJoin {

    enum Outcome: Equatable, Sendable {
        /// 沒有在等。
        case noPending
        /// 這台已經有家庭代碼（別的路已經接上）：等待清掉，什麼都不寫。
        case alreadyLinked
        /// 鏡射還沒到，或 Family 到了、小孩還沒接上：繼續等。
        case waiting
        /// 接上了：寫了代碼、角色清成 unknown、等待清掉。
        case attached(code: String)
        /// 帶來的是另一個家庭（小孩 id 沒有交集）：不接、等待留著；設定頁照舊顯示「家庭代碼遺失」卡。
        case notRelated
    }

    /// 進等待頁：記下查到的代碼與小孩 id。
    static func beginWaiting(code: String, snapshot: FamilySnapshotData,
                             defaults: UserDefaults = .standard) -> PendingSameAppleIDJoin {
        let pending = PendingSameAppleIDJoin(code: code, snapshot: snapshot)
        pending.save(in: defaults)
        return pending
    }

    /// `ContentView` 在 `families` 或家人變動時呼叫（有在等才做事）：鏡射帶來的家庭和查到的是同一個（小孩 id 有交集，
    /// `FamilyRejoinPolicy.looksLikeSameFamily`）→ 接上。**只寫代碼**：不呼叫 `generateFamilyCode`、不建 Family、不建家長、
    /// 不刪任何一列。
    ///
    /// 比對看的是 store 裡所有 Family 的小孩（不挑「主家庭」：分在哪一份都算）。1.17.4 審查 P2-3：快照裡的小孩**全部**
    /// 都在 store 裡才接上——照片多、分批匯入時只到一部分就寫代碼，第一輪同步會把還沒到的小孩新建成第二列（M3）。
    /// 一個都對不上而 store 已有小孩＝另一個家庭（`notRelated`，原因記在等待狀態上，P3-10）；store 還沒有任何小孩、
    /// 或只對上一部分＝繼續等。快照沒有小孩時分不出來，照 `looksLikeSameFamily` 放行。
    @discardableResult
    static func resolveIfArrived(families: [Family], defaults: UserDefaults = .standard) -> Outcome {
        guard let pending = PendingSameAppleIDJoin.load(in: defaults) else { return .noPending }
        if let current = defaults.string(forKey: "familyCode"), !current.isEmpty {
            PendingSameAppleIDJoin.clear(in: defaults)
            return .alreadyLinked
        }
        guard !families.isEmpty else { return .waiting }
        let localChildIds = Set(families.flatMap { ($0.profiles ?? []).filter { $0.role == .child }.map(\.id) })
        let remoteChildIds = Set(pending.childIds)
        if !remoteChildIds.isEmpty {
            if localChildIds.isEmpty { return .waiting }
            if localChildIds.isDisjoint(with: remoteChildIds) {
                if pending.unrelatedArrivedAt == nil {
                    var noted = pending
                    noted.unrelatedArrivedAt = Date()
                    noted.save(in: defaults)
                }
                return .notRelated
            }
            guard remoteChildIds.isSubset(of: localChildIds) else { return .waiting }
        } else {
            guard FamilyRejoinPolicy.looksLikeSameFamily(localChildIDs: localChildIds, remoteChildIDs: remoteChildIds) else {
                return .notRelated
            }
        }
        defaults.set(pending.code, forKey: "familyCode")
        // 同設定頁「重新連結原本的家庭」（SettingsView.applyImport）：這台的家庭資料來自同一個 Apple ID 的鏡射，
        // 分不出是不是建立家庭的那台 → 角色 unknown（刪除整個家庭仍要通過釘住建立者的預檢）。
        FamilyRoleStore.clear(in: defaults)
        FamilyDeletedNotice.clear(in: defaults)
        TravelShareSettings.removePendingZoneWipe(familyCode: pending.code)
        PendingSameAppleIDJoin.clear(in: defaults)
        return .attached(code: pending.code)
    }

    /// `OnboardingView.joinFamily` 的第一行：store 裡已經有 Family（查詢之後、按加入之前鏡射先到了）→ 不建 Family，
    /// 改走同一個接上（記下等待再 `resolveIfArrived`）。store 是空的 → nil（照舊建）。
    static func relinkIfStoreHasFamily(code: String, snapshot: FamilySnapshotData, context: ModelContext,
                                       defaults: UserDefaults = .standard) -> Outcome? {
        let families = (try? context.fetch(FetchDescriptor<Family>())) ?? []
        guard !families.isEmpty else { return nil }
        _ = beginWaiting(code: code, snapshot: snapshot, defaults: defaults)
        return resolveIfArrived(families: families, defaults: defaults)
    }

    /// 1.17.4 審查 P3-10：等待中、而且鏡射帶來的是另一個家庭時要顯示的一句（沒有＝nil）。
    /// 設定頁「家庭代碼遺失」卡也該顯示它（SettingsView 這一輪由實作者 A 在改，接線另做）。
    static func pendingNotice(defaults: UserDefaults = .standard) -> String? {
        PendingSameAppleIDJoin.load(in: defaults)?.unrelatedArrivedAt == nil ? nil : unrelatedFamilyInStoreMessage
    }

    // MARK: - 文案

    /// 等待頁標題（%@＝查到的家庭名稱）。
    static func waitingTitle(familyName: String) -> String {
        String(localized: "「\(familyName)」是用這個 Apple ID 建立的家庭")
    }

    static var waitingMessage: String {
        String(localized: "資料會由 iCloud 從這個 Apple ID 的其他裝置帶過來，不需要再加入。資料出現時畫面會自動切換。")
    }

    static var waitingFootnote: String {
        String(localized: "建立家庭的那台裝置要打開「啟用 iCloud 同步」；網路慢或照片多時可能要等幾分鐘。")
    }

    static var createHereConfirmTitle: String { String(localized: "在這台另外建立一份？") }

    static var createHereConfirmMessage: String {
        String(localized: "之後 iCloud 帶來原本的資料時，這台會出現兩份家庭資料，需要到「設定」合併。")
    }

    static var joinWithICloudOffWarning: String {
        String(localized: "這個家庭是用這個 Apple ID 建立的。加入後請不要在這台打開「啟用 iCloud 同步」，否則會出現兩份家庭資料。")
    }

    static var unrelatedFamilyInStoreMessage: String {
        String(localized: "這台裝置剛從 iCloud 載入了另一個家庭的資料，沒有再建立一份。請先查看目前的家庭，或到「設定」確認家庭代碼。")
    }
}
