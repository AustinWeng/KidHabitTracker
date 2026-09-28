import Foundation

// MARK: - §4.7 舊版覆寫的本機持久層（SYNC_1.17_SPEC.md §4.7、§5.5 緩解 4；SYNC_PR7_DESIGN.md §2.1、§1.4-2）
//
// 偵測（`CreatorServerState.legacyOverwrite`）是**一輪性的**：這一輪發布會把
// `extDataHash`／`extStarsWritten` 更新成現值，下一輪偵測就消失——卡片與「家裡有舊版裝置」
// 的警示會閃現即逝。所以 `noteCreatorRound` 偵測到時把結果 merge 進這裡（UserDefaults），
// UI 讀這裡：
//   * §2.1 舊版覆寫卡（每個 child 一張；家長做完決定才 `clearChild`）——`SyncConfirmationCardsView`。
//   * §1.4-2「最近刪除」與 held 橫幅的舊版警示（`hasRecentDetection`／`recentWriterName`）。
//   * §4.7 最後一條「設定頁列出最近 30 天寫過這個家庭的舊版裝置」（`recentWriters`；PR7 驗收必修 6）
//     ——設定頁 iCloud 同步區的 `LegacyWritersCard`。
//
// **開關關閉時這個 key 從來不會被寫**：唯一的寫入點在 `noteCreatorRound`（建立者路線）。
// 家庭清除／離開時隨 `MemberDeparture.clearLocalSyncState` 清掉；30 天自動修剪。

enum LegacyOverwriteStore {

    /// 和刪除紀錄同一個保留期：警示只講「最近 30 天」。
    static let retentionDays = 30

    /// 一個小孩的一筆覆寫（同 child 保留最新一筆）。
    struct ChildEntry: Codable, Sendable, Equatable {
        /// `extStarsWritten` 裡的值（1.17 上次寫出去的）。
        var recorded: StarsWrittenEntry
        /// 偵測當下 dataJSON 裡的值。
        var current: StarsWrittenEntry
        var deviceName: String?
        var writtenAt: Date?
        var detectedAt: Date
    }

    /// §4.7 最後一條：一台寫過這個家庭的舊版裝置（同一台以記錄上的 `deviceName` 原值區分）。
    struct Writer: Codable, Sendable, Equatable {
        /// 記錄上的 `deviceName` 原值。1.16 起寫的是 per-install 識別碼（UUID 形狀），畫面只顯示
        /// `displayName` 過得了的名字；nil＝記錄上沒有。
        var deviceName: String?
        /// 那台最後一次寫 family-<code> 的時間（記錄的 `updatedAt`／modificationDate）。
        var lastWrittenAt: Date?
        /// 這台最後一次偵測到它的時間（30 天修剪依據）。
        var lastDetectedAt: Date
    }

    struct State: Codable, Sendable, Equatable {
        /// childId.uuidString（大寫）→ 最新一筆。
        var children: [String: ChildEntry] = [:]
        /// 最近一次偵測到「舊版裝置寫過 dataJSON」（就算沒動到任何小孩的星星也記）。
        var lastDetectedAt: Date?
        var lastDeviceName: String?
        var lastWrittenAt: Date?
        /// §4.7 最後一條（PR7 驗收必修 6）：最近 30 天偵測到的每一台舊版寫入者，key＝`deviceName`
        /// 原值（沒有就是空字串）。**optional**：PR7 之前存下的 JSON 沒有這一欄，解碼照樣成功。
        var writers: [String: Writer]?

        init(children: [String: ChildEntry] = [:], lastDetectedAt: Date? = nil,
             lastDeviceName: String? = nil, lastWrittenAt: Date? = nil,
             writers: [String: Writer]? = nil) {
            self.children = children
            self.lastDetectedAt = lastDetectedAt
            self.lastDeviceName = lastDeviceName
            self.lastWrittenAt = lastWrittenAt
            self.writers = writers
        }
    }

    static func key(code: String) -> String { "LegacyOverwrite.\(code)" }

    static func load(code: String, in defaults: UserDefaults = .standard) -> State {
        guard !code.isEmpty, let data = defaults.data(forKey: key(code: code)),
              let state = try? JSONDecoder().decode(State.self, from: data)
        else { return State() }
        return state
    }

    static func save(_ state: State, code: String, in defaults: UserDefaults = .standard) {
        guard !code.isEmpty, let data = try? JSONEncoder().encode(state) else { return }
        defaults.set(data, forKey: key(code: code))
    }

    /// `noteCreatorRound` 的唯一寫入點：merge 這一輪的偵測結果（同 child 保留最新一筆），
    /// 順便修剪 30 天前的。
    static func record(_ overwrite: CreatorLegacyOverwrite, code: String, now: Date = .now,
                       in defaults: UserDefaults = .standard) {
        guard !code.isEmpty else { return }
        var state = load(code: code, in: defaults)
        state.lastDetectedAt = now
        state.lastDeviceName = overwrite.deviceName
        state.lastWrittenAt = overwrite.writtenAt
        var writers = state.writers ?? [:]
        writers[overwrite.deviceName ?? ""] = Writer(deviceName: overwrite.deviceName,
                                                     lastWrittenAt: overwrite.writtenAt,
                                                     lastDetectedAt: now)
        state.writers = writers
        for diff in overwrite.children {
            state.children[diff.childId.uuidString.uppercased()] = ChildEntry(
                recorded: diff.recorded,
                current: StarsWrittenEntry(diff.current),
                deviceName: overwrite.deviceName,
                writtenAt: overwrite.writtenAt,
                detectedAt: now)
        }
        save(pruned(state, now: now), code: code, in: defaults)
    }

    /// §2.1 卡片：家長對這個小孩做完決定（保留／改回／手動輸入）才清。
    static func clearChild(_ childId: UUID, code: String, in defaults: UserDefaults = .standard) {
        var state = load(code: code, in: defaults)
        state.children.removeValue(forKey: childId.uuidString.uppercased())
        save(state, code: code, in: defaults)
    }

    static func clear(code: String, in defaults: UserDefaults = .standard) {
        guard !code.isEmpty else { return }
        defaults.removeObject(forKey: key(code: code))
    }

    /// §1.4-2／§5.5 緩解 4：「最近 30 天偵測過舊版寫入者」。
    static func hasRecentDetection(code: String, now: Date = .now,
                                   within days: Int = retentionDays,
                                   in defaults: UserDefaults = .standard) -> Bool {
        guard let at = load(code: code, in: defaults).lastDetectedAt else { return false }
        let elapsed = now.timeIntervalSince(at)
        return elapsed <= Double(days) * 86_400 && elapsed >= -Double(days) * 86_400
    }

    /// 警示要講的裝置**顯示名**。1.16 的 `record.deviceName` 寫的是 per-install 識別碼
    /// （UUID）——長得像 UUID 的一律不顯示（回 nil，文案退回「家裡有裝置」的一般形）。
    static func recentWriterName(code: String, now: Date = .now,
                                 in defaults: UserDefaults = .standard) -> String? {
        guard hasRecentDetection(code: code, now: now, in: defaults) else { return nil }
        return displayName(load(code: code, in: defaults).lastDeviceName)
    }

    /// §4.7 最後一條：最近 30 天寫過這個家庭的舊版裝置，最後寫入的排前面（設定頁清單）。
    /// PR7 之前存的紀錄沒有 `writers`：用 `lastDeviceName`／`lastWrittenAt` 補成一台。
    static func recentWriters(code: String, now: Date = .now,
                              in defaults: UserDefaults = .standard) -> [Writer] {
        guard hasRecentDetection(code: code, now: now, in: defaults) else { return [] }
        let state = pruned(load(code: code, in: defaults), now: now)
        var writers = Array((state.writers ?? [:]).values)
        if writers.isEmpty, let detectedAt = state.lastDetectedAt {
            writers = [Writer(deviceName: state.lastDeviceName, lastWrittenAt: state.lastWrittenAt,
                              lastDetectedAt: detectedAt)]
        }
        return writers.sorted {
            let left = $0.lastWrittenAt ?? $0.lastDetectedAt
            let right = $1.lastWrittenAt ?? $1.lastDetectedAt
            if left != right { return left > right }
            return ($0.deviceName ?? "") < ($1.deviceName ?? "")
        }
    }

    /// UUID 形狀的識別碼不給人看。
    static func displayName(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty, UUID(uuidString: raw) == nil else { return nil }
        return raw
    }

    private static func pruned(_ state: State, now: Date) -> State {
        var state = state
        let cutoff = now.addingTimeInterval(-Double(retentionDays) * 86_400)
        state.children = state.children.filter { $0.value.detectedAt >= cutoff }
        if let writers = state.writers {
            let kept = writers.filter { $0.value.lastDetectedAt >= cutoff }
            state.writers = kept.isEmpty ? nil : kept
        }
        if let at = state.lastDetectedAt, at < cutoff {
            state.lastDetectedAt = nil
            state.lastDeviceName = nil
            state.lastWrittenAt = nil
        }
        return state
    }
}
