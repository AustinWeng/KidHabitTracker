import CloudKit
import Foundation

// MARK: - 1.17.4 第 3 項 3a：沿用同一個 Apple ID 上 ≤1.7 裝置的識別碼（DESIGN_dup_children_guard.md 第 3 節）
//
// ≤1.7 冷啟動讀 family-<code>，記錄的 `deviceName` 和自己的識別碼不同就跳「收到同步資料」；按［套用］是整份覆蓋
// 本機（等級重插、範本與獎勵重插並 cascade 掉指派與實例、快照沒有的小孩直接刪），同一個 Apple ID 經私有庫鏡射
// 把這些刪除帶進 1.17 那台——範圍外的歷史、已退役的範本與獎勵、parked 小孩（含日記）都救不回來。
//
//   1.7（Apple ID X）──寫 v3、deviceName＝legacy──► family-<code> ◄──讀── 1.17 建立者（Apple ID X）
//                                                         │              學：version ≤ 3、最後寫入者＝自己、
//                                                         │                  deviceName 非空且不是自己
//   1.7 冷啟動：deviceName＝自己 → 不跳 ◄──寫 deviceName＝legacy──┘   用：之後寫 family-<code> 的 deviceName
//
// 只動既有欄位 `deviceName` 的**值**：不加任何欄位、不改 schema。1.8 以後所有版本只寫不讀 `deviceName`
// （1.17 自己只拿它當 §4.7 卡上的名稱與舊版寫入者清單的鍵，真正的舊版寫入靠雜湊偵測），所以只有 ≤1.7 看得到差別。
// `extWriter`、vaultRef、整個家庭的刪除標記照舊用這台真正的識別碼。
//
// 學到的值是這台的本機狀態（UserDefaults `LegacyAlertMimic.<code>`，只留最新一台、不上傳）；180 天沒再看到
// v3 寫入就忘掉。建立者路線與開關關閉的 1.16 路線都用（指揮官決定，待 Austin 確認；見 `performSync` 的註解）。
enum LegacyAlertMimic {

    /// 多久沒再看到同一個 Apple ID 的 v3 寫入就忘掉（那台多半已經更新或不用了）。
    static let forgetAfterDays = 180

    /// ≤1.7 寫的快照版本上限（1.8 起是 v4，不讀 `deviceName`）。
    static let legacySnapshotVersion = 3

    struct Learned: Codable, Sendable, Equatable {
        /// 那台 ≤1.7 寫在記錄上的 `deviceName` 原值（它的 per-install 識別碼）。
        var deviceName: String
        var learnedAt: Date
        /// 最後一次讀到它的 v3 寫入。
        var lastSeenAt: Date
    }

    static func key(code: String) -> String { "LegacyAlertMimic.\(code)" }

    static func load(code: String, in defaults: UserDefaults = .standard) -> Learned? {
        guard !code.isEmpty, let data = defaults.data(forKey: key(code: code)) else { return nil }
        return try? JSONDecoder().decode(Learned.self, from: data)
    }

    static func save(_ learned: Learned, code: String, in defaults: UserDefaults = .standard) {
        guard !code.isEmpty, let data = try? JSONEncoder().encode(learned) else { return }
        defaults.set(data, forKey: key(code: code))
    }

    static func clear(code: String, in defaults: UserDefaults = .standard) {
        guard !code.isEmpty else { return }
        defaults.removeObject(forKey: key(code: code))
    }

    /// 最後寫入者是不是這台登入的 Apple ID：伺服器回 `__defaultOwner__` 就是自己（不必問身分）；回實名時
    /// 只有手上已經有這台的實名（建立者路線）才比得出來，拿不到一律當「不是」（寧可不學）。
    static func isSameAppleIDWriter(rawLastModifier: String?, me: String?) -> Bool {
        guard let raw = rawLastModifier, !raw.isEmpty else { return false }
        if raw == CKCurrentUserDefaultName { return true }
        guard let me, !me.isEmpty else { return false }
        return raw == me
    }

    /// 這筆記錄是同一個 Apple ID 上 ≤1.7 寫的 → 回它的識別碼；不是 → nil。純函式。
    static func legacyWriter(of record: FamilyRecordDTO, me: String?, ownDeviceName: String) -> String? {
        guard let data = record.dataJSON, let version = SnapshotVersionProbe.version(of: data),
              version <= legacySnapshotVersion else { return nil }
        guard isSameAppleIDWriter(rawLastModifier: record.lastModifiedUserRecordName, me: me) else { return nil }
        guard let name = record.deviceName, !name.isEmpty, name != ownDeviceName else { return nil }
        return name
    }

    /// 學：每次讀到 family-<code> 都呼叫（同步函式，不多一個 await）。同一台再看到只更新 `lastSeenAt`；
    /// 換了一台（或那台重裝換了識別碼）就換成新的（只留最新一台）。
    static func learn(from record: FamilyRecordDTO, me: String?, ownDeviceName: String, code: String,
                      now: Date = Date(), in defaults: UserDefaults = .standard) {
        // 1.17.4 審查 P3-6：讀到的記錄上還掛著學到的名字（那台 ≤1.7 寫的 v3，或這台／兄弟裝置沿用寫出去的 v4）就算
        // 「還看得到」。只開來看、不編輯的 1.7 從不寫 v3，只看 v3 的話 180 天後會被忘掉，它冷啟動又會跳提示。
        // 180 天的計時因此變成「記錄上已經 180 天不是它的名字」（例如沒學到的兄弟建立者一直寫自己的識別碼）。
        if var learned = load(code: code, in: defaults), let seen = record.deviceName, seen == learned.deviceName {
            learned.lastSeenAt = now
            save(learned, code: code, in: defaults)
            return
        }
        guard let name = legacyWriter(of: record, me: me, ownDeviceName: ownDeviceName) else { return }
        var learned = load(code: code, in: defaults)
        if learned?.deviceName == name {
            learned?.lastSeenAt = now
        } else {
            learned = Learned(deviceName: name, learnedAt: now, lastSeenAt: now)
        }
        if let learned { save(learned, code: code, in: defaults) }
    }

    /// 用：這一輪寫 family-<code> 的 `deviceName`。沒學到、或超過 180 天沒再看到（順手忘掉）→ 這台自己的識別碼。
    static func recordDeviceName(code: String, own: String, now: Date = Date(),
                                 in defaults: UserDefaults = .standard) -> String {
        guard let learned = load(code: code, in: defaults) else { return own }
        let limit = TimeInterval(forgetAfterDays) * 86_400
        guard now.timeIntervalSince(learned.lastSeenAt) <= limit else {
            clear(code: code, in: defaults)
            return own
        }
        return learned.deviceName.isEmpty ? own : learned.deviceName
    }
}
