import Foundation

// MARK: - §6.1 單向期間的舊修改：偵測
//
// 規格 SYNC_1.17_SPEC.md §6.1、設計 SYNC_PR5_DESIGN.md §4.1。
//
// 這一整個檔案是 **nonisolated 純函式**：輸入是兩份 `FamilySnapshotData`（本機剛匯出的、
// 剛從伺服器讀到的 canonical），輸出是一份值型別報告。沒有 store、沒有 UserDefaults、
// 沒有時間來源以外的副作用，所以可以在背景跑，單元測試也只要構造兩份快照。
//
// 這份報告有兩個用途，而且**只有第一種會刪東西**：
//   1. `MemberActivationFlow` 拿 `localOnly` ＋ `localOnlyChildren` 去建捨棄清單；
//   2. `MemberActivationView` 拿全部五類去給家長看。
// `locallyEdited`／`locallyDeleted`／`starDiffs` 只是「會被 canonicalWins 對齊掉」的東西，
// **不進捨棄清單**（§6.2 第 2 步）：它們是全家共用的實體，對齊之後家長再改就照常送出。

/// 報告裡的一筆。`title`／`detail` 只給畫面看，**絕對不進任何雲端欄位**
/// （成員記錄在公開庫，`_icloud` 都讀得到；捨棄清單只放 id、kind 與版本）。
struct LegacyChangeItem: Sendable, Equatable, Identifiable, Hashable {

    /// 實體 id。
    var id: UUID
    /// `DiscardedEntry.Kind` 的字串。
    var kind: String
    /// 顯示用名稱（任務標題、獎勵名稱、小孩名字…）。
    var title: String
    /// 進捨棄清單時的 `discardedVersion`。nil ＝ 這個實體本來就沒有 `updatedAt`。
    var updatedAt: Date?
    /// 「點數 2 → 3」這一類的補充說明。
    var detail: String?

    init(id: UUID, kind: String, title: String, updatedAt: Date? = nil, detail: String? = nil) {
        self.id = id
        self.kind = kind
        self.title = title
        self.updatedAt = updatedAt
        self.detail = detail
    }
}

/// 星星差異。規格 §6.2 明寫「星星要寫出兩個數字」，所以兩邊的值都帶著。
struct StarDiffItem: Sendable, Equatable, Identifiable, Hashable {

    /// childId。
    var id: UUID
    var childName: String
    var localStars: Int
    var canonicalStars: Int
    var localTotal: Int
    var canonicalTotal: Int

    /// 1.17.1 第二輪（A）：開始雙向同步之後、**不含新的保留事件**時這台會顯示的值＝canonical ＋
    /// 「啟用後仍會留在成員記錄上的這台自己的事件」的效果（`MemberActivationPlanner.valuesAfterActivation`）。
    /// nil＝沒有這種事件，和 canonical 一樣。
    var expectedStars: Int? = nil
    var expectedTotal: Int? = nil

    /// 只有「目前星星」不同時畫面就只寫一組數字，總星數不同才多寫一行。
    var totalDiffers: Bool { localTotal != canonicalTotal }

    /// 開始之後（不含新的保留事件）這台會顯示幾顆。
    var afterStars: Int { expectedStars ?? canonicalStars }
    var afterTotal: Int { expectedTotal ?? canonicalTotal }

    // MARK: 1.17.1「保留這台多出的星星」

    /// 這台的目前星星比「開始之後會顯示的值」多＝可以保留（畫面上的 Toggle 只對這種小孩有效）。
    /// 比它少或一樣的小孩一律以家庭資料為準——**只補、絕不扣**。
    ///
    /// 第二輪（A）：比的是 `afterStars`（canonical ＋ 啟用後仍留著的自己事件），不是 canonical——
    /// 那些事件的效果本機值早就含著（同一個 Apple ID 的第二台鏡射來的、④ 失敗前已經記下的保留事件），
    /// 再拿「本機 − canonical」當差額就是重複加星（F3、F10）。
    var canKeepLocalStars: Bool { localStars > afterStars }

    /// 保留時要補送的目前星星淨差額（local − after；不能保留時是 0）。
    var keepCurrentDelta: Int { canKeepLocalStars ? localStars - afterStars : 0 }

    /// 保留時要補送的累積星星淨差額：max(0, localTotal − afterTotal)，累積只加不減（等級不倒退）。
    /// 不能保留時是 0。
    var keepTotalDelta: Int { canKeepLocalStars ? max(0, localTotal - afterTotal) : 0 }
}

/// §6.1 的四類 ＋ §6.3 獨立一區的小孩。
struct LegacyChangeReport: Sendable, Equatable {

    /// 只有這台有——**唯一會進捨棄清單**的一類。
    var localOnly: [LegacyChangeItem] = []
    /// 這台改得比較新（canonicalWins 會退回 canonical 的值）。
    var locallyEdited: [LegacyChangeItem] = []
    /// 這台刪了、別人還在（canonicalWins 會從 canonical 重建）。
    var locallyDeleted: [LegacyChangeItem] = []
    /// 星星不同（canonicalWins 會退回 canonical 的值）。
    var starDiffs: [StarDiffItem] = []
    /// §6.3：只存在這台的小孩。**不自動移除**，畫面上獨立成一區。
    var localOnlyChildren: [LegacyChangeItem] = []

    /// 五類全空＝沒有東西要給家長看，直接啟用、不打擾（設計 §6 的 `.nothing`）。
    var isEmpty: Bool {
        localOnly.isEmpty && locallyEdited.isEmpty && locallyDeleted.isEmpty
            && starDiffs.isEmpty && localOnlyChildren.isEmpty
    }

    /// 畫面標題上的「有 N 項修改沒有傳給建立家庭的那支手機」。
    /// **不含 `localOnlyChildren`**：那一區的小孩不會被移除，併進總數會誤導。
    var changeCount: Int {
        localOnly.count + locallyEdited.count + locallyDeleted.count + starDiffs.count
    }

    /// 1.17.1：至少一個小孩這台的目前星星比家庭資料多（「保留這台多出的星星」才有意義）。
    var hasKeepableStars: Bool { starDiffs.contains(where: \.canKeepLocalStars) }
}

enum LegacyChangeScanner {

    // MARK: - 入口

    /// 比對「本機匯出的快照」與「剛讀到的 canonical」，分成 §6.1 的四類。
    ///
    /// - Parameters:
    ///   - local: `mergeRemote` 之後匯出的本機快照（**不要剝旅行四欄之外的東西**，
    ///     捨棄清單的版本號要看得到真正的 `updatedAt`）。
    ///   - canonical: 剛從 `family-<code>` 讀到、**還沒**合併進本機的伺服器快照。
    ///   - pendingSchedulerInstanceIds: 排程器自動產生、狀態仍是 pending 的實例
    ///     （`schedulerGeneratedInstanceIds(in:)`）。這些完全不列入——`TaskSchedulerService`
    ///     每台各自以新 UUID 產生，建立者當天還沒開 App 時 canonical 本來就沒有這一筆。
    ///     少了這一條，「啟用當天小孩在這台完成今日任務」會被當成要捨棄的東西（設計 §8.2）。
    ///   - valuesAfterActivation: 1.17.1 第二輪（A）：開始之後、不含新的保留事件時每個小孩會顯示的星星
    ///     （`MemberActivationPlanner.valuesAfterActivation`：canonical ＋ 啟用後仍留在記錄上的這台自己的事件）。
    ///     沒給的小孩以 canonical 為準（＝以前的行為）。
    static func scan(local: FamilySnapshotData,
                     canonical: FamilySnapshotData,
                     pendingSchedulerInstanceIds: Set<UUID>,
                     valuesAfterActivation: [UUID: StarsValue] = [:],
                     now: Date = .now) -> LegacyChangeReport {
        var report = LegacyChangeReport()

        let canonicalTombstones = tombstoneMap(canonical.tombstones)
        let localTombstones = tombstoneMap(local.tombstones)

        // -- 小孩：先算，因為「只在這台的小孩」會讓他整棵子樹退出比對（§6.3） ------
        var canonicalChildren: [UUID: FamilySnapshotData.ChildSnap] = [:]
        for child in canonical.children { if let id = child.id { canonicalChildren[id] = child } }
        var localChildren: [UUID: FamilySnapshotData.ChildSnap] = [:]
        for child in local.children { if let id = child.id { localChildren[id] = child } }

        var localOnlyChildIds: Set<UUID> = []
        for child in local.children {
            guard let id = child.id else { continue }   // 沒有 id 的舊快照配不到 canonical，不碰
            if canonicalChildren[id] != nil { continue }
            let key = TombstoneKey(id: id, kind: DiscardedEntry.Kind.profile)
            if canonicalTombstones[key] != nil { continue }   // canonical 已經知道他被刪了
            localOnlyChildIds.insert(id)
            report.localOnlyChildren.append(
                LegacyChangeItem(id: id, kind: DiscardedEntry.Kind.profile,
                                 title: child.name, updatedAt: child.updatedAt)
            )
        }

        // 兩邊都有的小孩：名字／頭像／生日／性別改過就是「這台改過」。
        for (id, localChild) in localChildren {
            guard let canonicalChild = canonicalChildren[id] else { continue }
            guard isNewer(localChild.updatedAt, than: canonicalChild.updatedAt) else { continue }
            guard let detail = profileDifference(local: localChild, canonical: canonicalChild) else { continue }
            report.locallyEdited.append(
                LegacyChangeItem(id: id, kind: DiscardedEntry.Kind.profile,
                                 title: localChild.name, updatedAt: localChild.updatedAt, detail: detail)
            )
        }

        // 這台刪掉、canonical 還活著的小孩。
        for (key, deletedAt) in localTombstones where key.kind == DiscardedEntry.Kind.profile {
            guard canonicalTombstones[key] == nil, let child = canonicalChildren[key.id] else { continue }
            report.locallyDeleted.append(
                LegacyChangeItem(id: key.id, kind: key.kind, title: child.name, updatedAt: deletedAt)
            )
        }

        // -- 家庭層級的三種：等級、範本、獎勵 -------------------------------------
        compare(
            localItems: local.levelDefinitions.compactMap { level in level.id.map { ($0, level) } },
            canonicalItems: canonical.levelDefinitions.compactMap { level in level.id.map { ($0, level) } },
            kind: DiscardedEntry.Kind.level,
            title: { $0.name }, updatedAt: { $0.updatedAt },
            difference: levelDifference,
            tombstones: (local: localTombstones, canonical: canonicalTombstones),
            into: &report
        )
        compare(
            localItems: local.taskTemplates.compactMap { t in t.id.map { ($0, t) } },
            canonicalItems: canonical.taskTemplates.compactMap { t in t.id.map { ($0, t) } },
            kind: DiscardedEntry.Kind.template,
            title: { $0.title }, updatedAt: { $0.updatedAt },
            difference: templateDifference,
            tombstones: (local: localTombstones, canonical: canonicalTombstones),
            into: &report
        )
        compare(
            localItems: local.rewards.compactMap { r in r.id.map { ($0, r) } },
            canonicalItems: canonical.rewards.compactMap { r in r.id.map { ($0, r) } },
            kind: DiscardedEntry.Kind.reward,
            title: { $0.title }, updatedAt: { $0.updatedAt },
            difference: rewardDifference,
            tombstones: (local: localTombstones, canonical: canonicalTombstones),
            into: &report
        )

        // -- 小孩底下的兩種：指派、成長紀錄 ---------------------------------------
        // `localOnlyChildIds` 的小孩整棵子樹都不列入：他不會被移除（§6.3），
        // 他的指派與成長紀錄也就不會消失，列出來只會嚇到家長（而且 canonicalWins
        // 的規則 4 本來就不碰他們）。
        compare(
            localItems: nestedAssignments(local.children, excluding: localOnlyChildIds),
            canonicalItems: nestedAssignments(canonical.children, excluding: []),
            kind: DiscardedEntry.Kind.assignment,
            title: { $0.templateTitle }, updatedAt: { $0.updatedAt },
            difference: assignmentDifference,
            tombstones: (local: localTombstones, canonical: canonicalTombstones),
            into: &report
        )
        compare(
            localItems: nestedGrowth(local.children, excluding: localOnlyChildIds),
            canonicalItems: nestedGrowth(canonical.children, excluding: []),
            kind: DiscardedEntry.Kind.growth,
            title: { growthTitle($0) }, updatedAt: { $0.updatedAt },
            difference: growthDifference,
            tombstones: (local: localTombstones, canonical: canonicalTombstones),
            into: &report
        )

        // -- 頂層陣列的兩種：約定、兌換（只靠 childId 歸屬） -----------------------
        compare(
            localItems: (local.penalties ?? []).filter { !isOwnedByLocalOnlyChild($0.childId, localOnlyChildIds) }
                .map { ($0.id, $0) },
            canonicalItems: (canonical.penalties ?? []).map { ($0.id, $0) },
            kind: DiscardedEntry.Kind.penalty,
            title: { $0.reason }, updatedAt: { $0.updatedAt },
            difference: penaltyDifference,
            tombstones: (local: localTombstones, canonical: canonicalTombstones),
            into: &report
        )
        compare(
            localItems: (local.redemptions ?? []).filter { !isOwnedByLocalOnlyChild($0.childId, localOnlyChildIds) }
                .map { ($0.id, $0) },
            canonicalItems: (canonical.redemptions ?? []).map { ($0.id, $0) },
            kind: DiscardedEntry.Kind.redemption,
            title: { $0.rewardTitle ?? String(localized: "兌換") }, updatedAt: { $0.updatedAt },
            difference: redemptionDifference,
            tombstones: (local: localTombstones, canonical: canonicalTombstones),
            into: &report
        )

        // -- 任務實例：以 (assignmentId, 日期) 對應，不只看 id ---------------------
        scanInstances(local: local, canonical: canonical,
                      pendingSchedulerInstanceIds: pendingSchedulerInstanceIds,
                      localOnlyChildIds: localOnlyChildIds, into: &report)

        // -- 星星：兩邊都有的小孩才比（只在這台的小孩沒有 canonical 值可比） --------
        // 1.17.1 第二輪（A）：比的是「開始之後會顯示的值」（canonical ＋ 啟用後仍留著的自己事件）。
        // 這個小孩有留著的事件（開始後的值 ≠ canonical）時，**淨差額 ≤ 0 不列**：差異由那些事件交代得出來（第二台鏡射來的
        // 保留事件、④ 失敗前記下的事件），對齊之後 ⑥a 會把它們加回來，不提供保留、也不寫「會變成 N 顆」（F10）。
        // 沒有留著的事件時照舊：和 canonical 不同就列（這台比較少的小孩也列，開始後以家庭資料為準）。
        for (id, localChild) in localChildren {
            guard let canonicalChild = canonicalChildren[id] else { continue }
            let after = valuesAfterActivation[id]
            let afterStars = after?.currentStars ?? canonicalChild.currentStars
            let afterTotal = after?.totalStarsEarned ?? canonicalChild.totalStarsEarned
            let explainedByEvents = afterStars != canonicalChild.currentStars
                || afterTotal != canonicalChild.totalStarsEarned
            if explainedByEvents {
                guard localChild.currentStars > afterStars else { continue }
            } else {
                guard localChild.currentStars != afterStars
                        || localChild.totalStarsEarned != afterTotal else { continue }
            }
            report.starDiffs.append(
                StarDiffItem(id: id, childName: localChild.name,
                             localStars: localChild.currentStars,
                             canonicalStars: canonicalChild.currentStars,
                             localTotal: localChild.totalStarsEarned,
                             canonicalTotal: canonicalChild.totalStarsEarned,
                             expectedStars: after?.currentStars,
                             expectedTotal: after?.totalStarsEarned)
            )
        }

        return sorted(report)
    }

    /// §6.1 的第一條「不列入比對」：排程器自動產生、狀態仍是 pending 的實例。
    ///
    /// 判定**不靠「是不是今天」**，靠的是「這一筆從來沒有被推進過」：
    /// pending ＋ 沒送出 ＋ 沒審核 ＋ 沒給點數。`TaskSchedulerService.swift:13-70`
    /// 每台各自以新 UUID 產生今天的實例，所以建立者當天還沒開 App 時，canonical
    /// 本來就沒有這一筆——把它算成「只有這台有」會在啟用當天挖掉小孩剛做完的任務。
    static func schedulerGeneratedInstanceIds(in snapshot: FamilySnapshotData) -> Set<UUID> {
        Set((snapshot.instances ?? []).filter { !isAdvanced($0) }.map(\.id))
    }

    /// 報告轉成捨棄清單（§6.2 第 2 步）：**只收「只有這台有」**。
    ///
    /// `locallyEdited`／`locallyDeleted`／`starDiffs` 不進清單——它們是全家共用的實體，
    /// 第 3 步 canonicalWins 對齊之後本機已經回到 canonical 的值，之後的新修改自然照常送出。
    static func discardList(from report: LegacyChangeReport) -> DiscardList {
        let entries = (report.localOnly + report.localOnlyChildren).map {
            DiscardedEntry(id: $0.id, kind: $0.kind, discardedVersion: $0.updatedAt ?? .distantPast)
        }
        return DiscardList(entries: entries)
    }

    /// §6.4：第二台用記錄上的捨棄清單過濾自己算出來的報告。
    ///
    /// 只過濾 `localOnly` 與 `localOnlyChildren`——另外三類是「和 canonical 的差異」，
    /// 捨棄清單擋的是「匯出時不要送出這一版」，兩件事不一樣：第一台捨棄過的東西如果
    /// 在這台又被家長改新了（`updatedAt > discardedVersion`），`blocks` 會放行，
    /// 這台就該再問一次（F20：清單不是永久黑名單）。
    static func filtered(_ report: LegacyChangeReport, with list: DiscardList) -> LegacyChangeReport {
        guard !list.isEmpty else { return report }
        var filtered = report
        filtered.localOnly = report.localOnly.filter {
            !list.blocks(id: $0.id, kind: $0.kind, updatedAt: $0.updatedAt)
        }
        filtered.localOnlyChildren = report.localOnlyChildren.filter {
            !list.blocks(id: $0.id, kind: $0.kind, updatedAt: $0.updatedAt)
        }
        return filtered
    }

    /// §6.5 換世代的簡短版：只列星星差異與「關閉期間這台做了、沒有傳回去的修改」。
    ///
    /// 「關閉期間的修改」和第一次啟用是**同一個 `scan`**（關閉期間本機照樣改、
    /// canonical 照樣被建立者更新），差別只在畫面文案與「舊世代 outbox 的事件」。
    static func generationReport(_ report: LegacyChangeReport) -> LegacyChangeReport {
        report
    }

    // MARK: - 逐類比對（泛型骨架）

    /// 三類判定寫在同一個地方，避免七種實體各寫一份、其中一份忘了查 tombstone。
    private static func compare<T>(
        localItems: [(UUID, T)],
        canonicalItems: [(UUID, T)],
        kind: String,
        title: (T) -> String,
        updatedAt: (T) -> Date?,
        difference: (T, T) -> String??,
        tombstones: (local: [TombstoneKey: Date], canonical: [TombstoneKey: Date]),
        into report: inout LegacyChangeReport
    ) {
        var canonicalById: [UUID: T] = [:]
        for (id, item) in canonicalItems { canonicalById[id] = item }

        for (id, item) in localItems {
            let key = TombstoneKey(id: id, kind: kind)
            guard let canonicalItem = canonicalById[id] else {
                // 只有這台有——除非 canonical 已經知道它被刪了（那不是「新增」，
                // 是「別人刪了、這台還留著」，canonicalWins 會照 canonical 的標記收掉）。
                guard tombstones.canonical[key] == nil else { continue }
                report.localOnly.append(
                    LegacyChangeItem(id: id, kind: kind, title: title(item), updatedAt: updatedAt(item))
                )
                continue
            }
            // 兩邊都有：本機比較新，而且內容真的不同。
            guard isNewer(updatedAt(item), than: updatedAt(canonicalItem)) else { continue }
            guard let detail = difference(item, canonicalItem) else { continue }
            report.locallyEdited.append(
                LegacyChangeItem(id: id, kind: kind, title: title(item),
                                 updatedAt: updatedAt(item), detail: detail)
            )
        }

        // 這台刪了、canonical 還活著。
        for (key, deletedAt) in tombstones.local where key.kind == kind {
            guard tombstones.canonical[key] == nil, let item = canonicalById[key.id] else { continue }
            report.locallyDeleted.append(
                LegacyChangeItem(id: key.id, kind: kind, title: title(item), updatedAt: deletedAt)
            )
        }
    }

    // MARK: - 任務實例

    private static func scanInstances(local: FamilySnapshotData,
                                      canonical: FamilySnapshotData,
                                      pendingSchedulerInstanceIds: Set<UUID>,
                                      localOnlyChildIds: Set<UUID>,
                                      into report: inout LegacyChangeReport) {
        // canonical 的索引同時建兩份：id 與 (assignmentId, 日期)。規格 §6.1 的
        // 「任務實例的特別規則」說對應要看後者——同一天同一個指派，兩台各自以新
        // UUID 產生的實例其實是同一筆。
        // 索引與配對規則和 `canonicalWinsMerge` 共用同一份實作，避免「畫面說會移除、
        // 合併卻沒移除」這種兩邊漂走的結果。
        let canonicalIndex = SnapshotMergeService.CanonicalInstanceIndex(canonical.instances ?? [])

        for snap in local.instances ?? [] {
            // ① 排程器產生、沒被碰過的：完全不列入（§6.1）。
            guard !pendingSchedulerInstanceIds.contains(snap.id), isAdvanced(snap) else { continue }
            // ② 只在這台的小孩，他的實例跟著他留下（§6.3）。
            if isOwnedByLocalOnlyChild(snap.childId, localOnlyChildIds) { continue }

            guard let counterpart = canonicalIndex.counterpart(of: snap) else {
                report.localOnly.append(
                    LegacyChangeItem(id: snap.id, kind: DiscardedEntry.Kind.instance,
                                     title: instanceTitle(snap), updatedAt: snap.updatedAt,
                                     detail: statusText(snap.status))
                )
                continue
            }
            guard let detail = instanceDifference(snap, counterpart) else { continue }
            report.locallyEdited.append(
                LegacyChangeItem(id: snap.id, kind: DiscardedEntry.Kind.instance,
                                 title: instanceTitle(snap), updatedAt: snap.updatedAt, detail: detail)
            )
        }
    }

    /// 被推進過狀態＝送出、通過、退回、給過點數其中之一。
    private static func isAdvanced(_ snap: FamilySnapshotData.InstanceSnap) -> Bool {
        !(snap.status == TaskStatus.pending.rawValue
          && snap.submittedAt == nil
          && snap.reviewedAt == nil
          && snap.pointsAwarded == 0)
    }

    // MARK: - 內容比對（回 nil ＝ 內容相同）
    //
    // 每個函式回 `String??`：外層 nil ＝「內容一樣，不是修改」，內層 nil ＝
    // 「有改，但沒有適合寫成一句話的細節」。

    private static func levelDifference(_ l: FamilySnapshotData.LevelSnap,
                                        _ c: FamilySnapshotData.LevelSnap) -> String?? {
        guard l.name != c.name || l.requiredStars != c.requiredStars
                || l.order != c.order || l.iconName != c.iconName else { return nil }
        if l.requiredStars != c.requiredStars {
            return String(localized: "需要星數 \(c.requiredStars) → \(l.requiredStars)")
        }
        return .some(nil)
    }

    private static func templateDifference(_ l: FamilySnapshotData.TemplateSnap,
                                           _ c: FamilySnapshotData.TemplateSnap) -> String?? {
        guard l.title != c.title || l.taskDescription != c.taskDescription
                || l.iconName != c.iconName || l.category != c.category
                || l.difficulty != c.difficulty || l.pointValue != c.pointValue
                || l.requiresProof != c.requiresProof || l.sortOrder != c.sortOrder else { return nil }
        if l.pointValue != c.pointValue { return String(localized: "點數 \(c.pointValue) → \(l.pointValue)") }
        if l.title != c.title { return String(localized: "名稱 \(c.title) → \(l.title)") }
        return .some(nil)
    }

    private static func rewardDifference(_ l: FamilySnapshotData.RewardSnap,
                                         _ c: FamilySnapshotData.RewardSnap) -> String?? {
        guard l.title != c.title || l.cost != c.cost || l.iconName != c.iconName
                || l.tier != c.tier || l.rewardDescription != c.rewardDescription
                || l.sortOrder != c.sortOrder else { return nil }
        if l.cost != c.cost { return String(localized: "點數 \(c.cost) → \(l.cost)") }
        if l.title != c.title { return String(localized: "名稱 \(c.title) → \(l.title)") }
        return .some(nil)
    }

    private static func assignmentDifference(_ l: FamilySnapshotData.AssignmentSnap,
                                             _ c: FamilySnapshotData.AssignmentSnap) -> String?? {
        guard l.recurrenceRule != c.recurrenceRule || l.isActive != c.isActive
                || l.templateId != c.templateId || l.templateTitle != c.templateTitle else { return nil }
        if l.isActive != c.isActive {
            return l.isActive ? String(localized: "改成進行中") : String(localized: "改成停用")
        }
        return .some(nil)
    }

    private static func growthDifference(_ l: FamilySnapshotData.GrowthSnap,
                                         _ c: FamilySnapshotData.GrowthSnap) -> String?? {
        guard l.date != c.date || l.heightCm != c.heightCm
                || l.weightKg != c.weightKg || l.note != c.note else { return nil }
        return .some(nil)
    }

    private static func penaltyDifference(_ l: FamilySnapshotData.PenaltySnap,
                                          _ c: FamilySnapshotData.PenaltySnap) -> String?? {
        guard l.reason != c.reason || l.stars != c.stars || l.redeemedStars != c.redeemedStars
                || l.status != c.status || l.makeupInstanceId != c.makeupInstanceId
                || l.makeupTitle != c.makeupTitle else { return nil }
        if l.status != c.status { return String(localized: "狀態 \(c.status) → \(l.status)") }
        return .some(nil)
    }

    private static func redemptionDifference(_ l: FamilySnapshotData.RedemptionSnap,
                                             _ c: FamilySnapshotData.RedemptionSnap) -> String?? {
        guard l.status != c.status || l.pointsSpent != c.pointsSpent
                || l.decidedAt != c.decidedAt || l.rewardId != c.rewardId
                || l.childId != c.childId else { return nil }
        if l.status != c.status { return String(localized: "狀態 \(c.status) → \(l.status)") }
        return .some(nil)
    }

    private static func instanceDifference(_ l: FamilySnapshotData.InstanceSnap,
                                           _ c: FamilySnapshotData.InstanceSnap) -> String? {
        guard l.status != c.status || l.pointsAwarded != c.pointsAwarded
                || l.submittedAt != c.submittedAt || l.reviewedAt != c.reviewedAt
                || l.rejectionReason != c.rejectionReason else { return nil }
        if l.status != c.status {
            return String(localized: "\(statusText(c.status)) → \(statusText(l.status))")
        }
        if l.pointsAwarded != c.pointsAwarded {
            return String(localized: "點數 \(c.pointsAwarded) → \(l.pointsAwarded)")
        }
        return statusText(l.status)
    }

    private static func profileDifference(local l: FamilySnapshotData.ChildSnap,
                                          canonical c: FamilySnapshotData.ChildSnap) -> String?? {
        // **星星不算在這裡**：星星自己有一區（`starDiffs`），而且 `starsUpdatedAt`
        // 和 `updatedAt` 是分開仲裁的（ChildSnap 的註解）。
        guard l.name != c.name || l.avatarName != c.avatarName
                || l.birthDate != c.birthDate || l.gender != c.gender else { return nil }
        if l.name != c.name { return String(localized: "名字 \(c.name) → \(l.name)") }
        return .some(nil)
    }

    // MARK: - 小工具

    private struct TombstoneKey: Hashable {
        var id: UUID
        var kind: String
    }

    /// 同一個 (id, kind) 取**最新**的那一筆刪除時間。
    private static func tombstoneMap(_ snaps: [FamilySnapshotData.TombstoneSnap]?) -> [TombstoneKey: Date] {
        var map: [TombstoneKey: Date] = [:]
        for snap in snaps ?? [] {
            let key = TombstoneKey(id: snap.id, kind: snap.kind)
            if let existing = map[key], existing >= snap.deletedAt { continue }
            map[key] = snap.deletedAt
        }
        return map
    }

    /// nil 當成 `distantPast`：本機沒有時間戳就不算「比較新」，不會誤判成修改。
    private static func isNewer(_ local: Date?, than canonical: Date?) -> Bool {
        (local ?? .distantPast) > (canonical ?? .distantPast)
    }

    private static func isOwnedByLocalOnlyChild(_ childId: UUID?, _ localOnlyChildIds: Set<UUID>) -> Bool {
        guard let childId else { return false }
        return localOnlyChildIds.contains(childId)
    }

    private static func nestedAssignments(_ children: [FamilySnapshotData.ChildSnap],
                                          excluding excluded: Set<UUID>)
    -> [(UUID, FamilySnapshotData.AssignmentSnap)] {
        children.flatMap { child -> [(UUID, FamilySnapshotData.AssignmentSnap)] in
            if let id = child.id, excluded.contains(id) { return [] }
            return child.assignments.compactMap { a in a.id.map { ($0, a) } }
        }
    }

    private static func nestedGrowth(_ children: [FamilySnapshotData.ChildSnap],
                                     excluding excluded: Set<UUID>)
    -> [(UUID, FamilySnapshotData.GrowthSnap)] {
        children.flatMap { child -> [(UUID, FamilySnapshotData.GrowthSnap)] in
            if let id = child.id, excluded.contains(id) { return [] }
            return (child.growthRecords ?? []).map { ($0.id, $0) }
        }
    }

    private static func growthTitle(_ snap: FamilySnapshotData.GrowthSnap) -> String {
        let day = StarEventLedger.dayKey(snap.date)
        return String(localized: "成長紀錄 \(day)")
    }

    private static func instanceTitle(_ snap: FamilySnapshotData.InstanceSnap) -> String {
        if let title = snap.makeupTitle, !title.isEmpty { return title }
        return String(localized: "任務 \(StarEventLedger.dayKey(snap.date))")
    }

    private static func statusText(_ raw: String) -> String {
        switch TaskStatus(rawValue: raw) {
        case .pending: return String(localized: "待完成")
        case .submitted: return String(localized: "已送出")
        case .approved: return String(localized: "已通過")
        case .rejected: return String(localized: "已退回")
        case .partial: return String(localized: "部分完成")
        case .expired: return String(localized: "已過期")
        case .none: return raw
        }
    }

    /// 報告的順序必須是決定性的：畫面會逐項列出來，兩次掃描的順序不同會讓家長
    /// 以為內容變了；測試也需要穩定的順序。
    private static func sorted(_ report: LegacyChangeReport) -> LegacyChangeReport {
        var sorted = report
        sorted.localOnly = report.localOnly.sorted(by: itemOrder)
        sorted.locallyEdited = report.locallyEdited.sorted(by: itemOrder)
        sorted.locallyDeleted = report.locallyDeleted.sorted(by: itemOrder)
        sorted.localOnlyChildren = report.localOnlyChildren.sorted(by: itemOrder)
        sorted.starDiffs = report.starDiffs.sorted {
            $0.childName == $1.childName ? $0.id.uuidString < $1.id.uuidString : $0.childName < $1.childName
        }
        return sorted
    }

    private static func itemOrder(_ a: LegacyChangeItem, _ b: LegacyChangeItem) -> Bool {
        if a.kind != b.kind { return a.kind < b.kind }
        if a.title != b.title { return a.title < b.title }
        return a.id.uuidString < b.id.uuidString
    }
}
