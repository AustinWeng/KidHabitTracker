import SwiftData
import SwiftUI

/// 1.17 PR7 §2：四種確認卡（SYNC_PR7_DESIGN.md §2；規格 §4.6、§4.7、§4.8、§4.3）。
///
/// 掛載位置：總覽（`DashboardView` 橫幅區、`PendingChildDeletionCard` 之前）＋設定頁
/// 同步區（可重入）。**開關關閉時一張卡都不會出現**：資料來源
/// （`LegacyOverwriteStore`／`UnexplainedStarStore`／`creatorPendingConfirmations`／
/// `creatorClampAlerts`／`creatorRebuiltNoticeEpoch`）全部只有兩條新路線會寫。
///
/// 順序（由上而下）：
///   1. §4.6 第 1 條「同步紀錄被舊版重建」資訊卡（［知道了］，不改資料、不用 PIN）。
///   2. §4.7 舊版覆寫卡（每個小孩一張；三顆按鈕都要 PIN）。
///   3. §4.8 無法解釋差異卡（寬限期後才出現；兩顆按鈕都要 PIN）。
///   4. §4.6 第 2 條舊世代事件卡（依小孩分組；套用／略過都要 PIN，預設［略過］）。
///   5. §4.3 星星夾到 0 的一次性橫幅（資訊卡，關閉即收）。
struct SyncConfirmationCardsView: View {

    @Environment(\.modelContext) private var modelContext
    @Environment(\.doodleTheme) private var theme
    @Query private var families: [Family]
    @Query private var allProfiles: [UserProfile]
    @AppStorage("familyCode") private var familyCode: String = ""

    private var syncService: CloudKitSyncService { .shared }

    /// 要先過家長 PIN 的決定。
    private enum CardAction: Identifiable {
        case legacy(childId: UUID, name: String, choice: LegacyOverwriteChoice)
        case unexplainedAdd(childId: UUID, name: String)
        case unexplainedAdopt(childId: UUID, name: String)
        case oldGeneration(ids: Set<UUID>, decision: DecidedStarEventSet.Decision)

        var id: String {
            switch self {
            case .legacy(let child, _, _): return "legacy-\(child.uuidString)"
            case .unexplainedAdd(let child, _): return "uxAdd-\(child.uuidString)"
            case .unexplainedAdopt(let child, _): return "uxAdopt-\(child.uuidString)"
            case .oldGeneration(let ids, let decision):
                return "oldgen-\(decision == .applied ? "apply" : "skip")-\(ids.count)"
            }
        }
    }

    private struct ManualEntry: Identifiable {
        let childId: UUID
        let name: String
        var id: UUID { childId }
    }

    private struct LegacyItem: Identifiable {
        let childId: UUID
        let entry: LegacyOverwriteStore.ChildEntry
        var id: UUID { childId }
    }

    @State private var pendingAction: CardAction?
    @State private var manualEntry: ManualEntry?
    @State private var manualText = ""
    /// UserDefaults 不是 Observable：兩個 store 的內容進 @State，
    /// onAppear／每輪同步完成／每次決定後 reload。
    @State private var legacyEntries: [LegacyItem] = []
    @State private var visibleDiffs: [UnexplainedStarDiff] = []
    /// §4.8 卡［加進家庭］的金額要用的出處（`SelfWrittenStars`）與安全閘（`StarSiblingWriters`）。
    @State private var starAnchors: [UUID: StarsValue] = [:]
    @State private var siblingWriterKnown = false
    /// 舊世代事件卡的展開狀態（預設收合，只看得到摘要與按鈕）。
    @State private var oldGenerationExpanded = false

    var body: some View {
        // 全部空 ⇒ 整個 view 不佔任何空間（Dashboard 的 VStack 與設定頁的 gate 都靠這件事）。
        Group {
            if syncService.creatorRebuiltNoticeEpoch != nil {
                rebuiltCard
            }
            ForEach(legacyEntries) { item in
                if let child = child(item.childId) {
                    legacyCard(child: child, entry: item.entry)
                }
            }
            ForEach(visibleDiffs, id: \.childId) { diff in
                if let child = child(diff.childId) {
                    unexplainedCard(child: child, diff: diff)
                }
            }
            if !syncService.creatorPendingConfirmations.isEmpty {
                oldGenerationCard(groups: OldGenerationGroup.groups(from: syncService.creatorPendingConfirmations))
            }
            ForEach(syncService.creatorClampAlerts, id: \.key) { entry in
                clampBanner(entry)
            }
        }
        .onAppear { reload() }
        .onChange(of: syncService.lastSyncTime) { _, _ in reload() }
        .onChange(of: syncService.lastDownloadSyncTime) { _, _ in reload() }
        .sheet(item: $pendingAction) { action in
            if let family = families.primary {
                ParentPINGateSheet(
                    family: family,
                    subtitle: pinSubtitle(for: action),
                    onVerified: {},
                    onVerifiedProof: { proof in perform(action, proof: proof) }
                )
            }
        }
        .alert(String(localized: "星星數"), isPresented: Binding(
            get: { manualEntry != nil },
            set: { if !$0 { manualEntry = nil } }
        ), presenting: manualEntry) { entry in
            TextField(String(localized: "星星數"), text: $manualText)
                .keyboardType(.numberPad)
            Button("取消", role: .cancel) { manualEntry = nil }
            Button("好") {
                if let target = Int(manualText), target >= 0 {
                    pendingAction = .legacy(childId: entry.childId, name: entry.name,
                                            choice: .manual(target))
                }
                manualEntry = nil
            }
        } message: { entry in
            Text("輸入「\(entry.name)」的星星應該是幾顆。差額會作為一筆調整傳給全家。")
        }
    }

    /// 設定頁的守門：有任何一張卡才長出那一列（空 Section row 在 insetGrouped 會留一條空白）。
    @MainActor
    static func hasAnyCard(service: CloudKitSyncService, code: String, now: Date = Date()) -> Bool {
        if service.creatorRebuiltNoticeEpoch != nil { return true }
        if !service.creatorPendingConfirmations.isEmpty { return true }
        if !service.creatorClampAlerts.isEmpty { return true }
        guard !code.isEmpty else { return false }
        if !LegacyOverwriteStore.load(code: code).children.isEmpty { return true }
        return !UnexplainedStarCard.visibleDiffs(UnexplainedStarStore.load(code: code), now: now).isEmpty
    }

    // MARK: - 1. §4.6 第 1 條：同步紀錄被舊版重建（資訊卡）

    private var rebuiltCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            cardHeader(icon: "exclamationmark.arrow.triangle.2.circlepath",
                       fill: theme.orange.opacity(0.45),
                       title: String(localized: "雲端的同步紀錄被舊版裝置重建過。成員需要重新允許（已全部改回等待允許）；無法確認的星星變動會等你確認，預設不套用。"))
            Button {
                syncService.acknowledgeExtrasRebuilt(code: familyCode)
            } label: {
                Text("知道了").frame(maxWidth: .infinity)
            }
            .buttonStyle(.doodle(.ghost, fullWidth: true))
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle(background: theme.cream)
        .doodleShadowOffsetPadding()
        .accessibilityElement(children: .combine)
    }

    // MARK: - 2. §4.7 舊版覆寫卡

    private func legacyCard(child: UserProfile, entry: LegacyOverwriteStore.ChildEntry) -> some View {
        let device = LegacyOverwriteStore.displayName(entry.deviceName)
            ?? String(localized: "未命名的裝置")
        let recorded = entry.recorded.currentStars
        let current = entry.current.currentStars
        return VStack(alignment: .leading, spacing: 10) {
            cardHeader(icon: "exclamationmark.triangle.fill",
                       fill: theme.orange.opacity(0.45),
                       title: String(localized: "建立家庭的 Apple ID 上有舊版裝置（裝置名稱：\(device)）改了「\(child.name)」的星星：1.17 記錄的是 \(recorded) 顆，現在是 \(current) 顆。"))
            Text("最近套用的變動可能被蓋掉。")
                .parentFont(.doodleBody(13))
                .parentInkSoft()
                .fixedSize(horizontal: false, vertical: true)
            // 1.17.4 第 3 項 3b：同一句提示（舊版裝置清單也有）。
            Text(LegacyWritersCard.skipLegacyApplyHint)
                .parentFont(.doodleBody(13))
                .parentInkSoft()
                .fixedSize(horizontal: false, vertical: true)
            if let writtenAt = entry.writtenAt {
                Text("最後寫入：\(FamilyMembersView.dateText(writtenAt))")
                    .parentFont(.doodleBody(12))
                    .parentInkSoft()
            }
            HStack(spacing: 10) {
                Button {
                    pendingAction = .legacy(childId: child.id, name: child.name, choice: .keepCurrent)
                } label: {
                    Text("保留 \(current)").frame(maxWidth: .infinity)
                }
                .buttonStyle(.doodle(.ghost, fullWidth: true))
                Button {
                    pendingAction = .legacy(childId: child.id, name: child.name, choice: .restoreRecorded)
                } label: {
                    Text("改成 \(recorded)").frame(maxWidth: .infinity)
                }
                .buttonStyle(.doodle(.primary, fullWidth: true))
            }
            Button {
                manualText = ""
                manualEntry = ManualEntry(childId: child.id, name: child.name)
            } label: {
                Text("手動輸入…")
            }
            .buttonStyle(.doodle(.ghost))
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle(background: theme.cream)
        .doodleShadowOffsetPadding()
    }

    // MARK: - 3. §4.8 無法解釋差異卡

    /// PR7 驗收必修 1：［加進家庭］只加「這台交代不出來的那一部分」（`addableDelta`），
    /// 卡片上講的數字就是這一筆；算不出安全的金額時只給［以家庭資料為準］（不可能重複加星的那顆）。
    private func unexplainedCard(child: UserProfile, diff: UnexplainedStarDiff) -> some View {
        let addable = UnexplainedStarCard.addableDelta(local: StarsValue(of: child),
                                                       recorded: starAnchors[child.id],
                                                       siblingWriterKnown: siblingWriterKnown)
        let currentDelta = addable?.cur ?? diff.currentDelta
        let totalDelta = addable?.tot ?? diff.totalDelta
        return VStack(alignment: .leading, spacing: 10) {
            cardHeader(icon: "questionmark.circle.fill",
                       fill: theme.orange.opacity(0.45),
                       title: String(localized: "這台「\(child.name)」的星星和家庭資料差 \(UnexplainedStarCard.signedDelta(currentDelta)) 顆，可能是同一個 Apple ID 上還沒更新的裝置加扣的。"))
            if totalDelta != currentDelta {
                Text("累積星星差 \(UnexplainedStarCard.signedDelta(totalDelta)) 顆。")
                    .parentFont(.doodleBody(13))
                    .parentInkSoft()
            }
            if addable == nil {
                Text("這台分辨不出這個差異來自哪裡，為了不重複加星，只能以家庭資料為準；需要的話可到「設定 → 小孩管理」點這個小孩，按「校正星星」調整。")
                    .parentFont(.doodleBody(13))
                    .parentInkSoft()
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                if addable != nil {
                    Button {
                        pendingAction = .unexplainedAdd(childId: child.id, name: child.name)
                    } label: {
                        Text("加進家庭").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.doodle(.primary, fullWidth: true))
                }
                Button {
                    pendingAction = .unexplainedAdopt(childId: child.id, name: child.name)
                } label: {
                    Text("以家庭資料為準").frame(maxWidth: .infinity)
                }
                .buttonStyle(.doodle(addable == nil ? .primary : .ghost, fullWidth: true))
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle(background: theme.cream)
        .doodleShadowOffsetPadding()
    }

    // MARK: - 4. §4.6 第 2 條：舊世代事件卡

    private func oldGenerationCard(groups: [OldGenerationGroup]) -> some View {
        let total = syncService.creatorPendingConfirmations.count
        let allIds = Set(syncService.creatorPendingConfirmations.map(\.id))
        return VStack(alignment: .leading, spacing: 10) {
            cardHeader(icon: "clock.arrow.circlepath",
                       fill: theme.orange.opacity(0.45),
                       title: String(localized: "有 \(total) 筆星星變動來自重新開啟同步之前的世代。這些變動可能已經套用過，再套用可能會重複。"))

            Button {
                withAnimation { oldGenerationExpanded.toggle() }
            } label: {
                HStack(spacing: 4) {
                    Text(oldGenerationExpanded
                         ? String(localized: "收合明細")
                         : String(localized: "展開明細"))
                    Image(systemName: oldGenerationExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption2.weight(.bold))
                }
                .parentFont(.doodleBody(13))
                .parentInkSoft()
            }
            .buttonStyle(.plain)

            if oldGenerationExpanded {
                ForEach(groups) { group in
                    oldGenerationGroupRows(group)
                }
            }

            // 預設［略過］（§4.6 明文）：略過用主要按鈕、套用用次要。
            HStack(spacing: 10) {
                Button {
                    pendingAction = .oldGeneration(ids: allIds, decision: .skipped)
                } label: {
                    Text("全部略過").frame(maxWidth: .infinity)
                }
                .buttonStyle(.doodle(.primary, fullWidth: true))
                Button {
                    pendingAction = .oldGeneration(ids: allIds, decision: .applied)
                } label: {
                    Text("全部套用").frame(maxWidth: .infinity)
                }
                .buttonStyle(.doodle(.ghost, fullWidth: true))
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle(background: theme.cream)
        .doodleShadowOffsetPadding()
    }

    @ViewBuilder
    private func oldGenerationGroupRows(_ group: OldGenerationGroup) -> some View {
        let name = child(group.childId)?.name ?? String(localized: "小孩")
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("「\(name)」・\(group.events.count) 筆")
                    .parentFont(.doodleHandwrite(15))
                    .parentInk()
                Spacer(minLength: 8)
                // PR7 驗收建議 7：分組的兩顆按鈕要念出是哪個小孩、幾筆（畫面上看得到左邊的名字，
                // VoiceOver 逐顆掃過去時只聽得到「略過」「套用」）。
                Button(String(localized: "略過")) {
                    pendingAction = .oldGeneration(ids: group.ids, decision: .skipped)
                }
                .buttonStyle(.doodle(.ghost))
                .accessibilityLabel(String(localized: "略過「\(name)」的 \(group.events.count) 筆"))
                Button(String(localized: "套用")) {
                    pendingAction = .oldGeneration(ids: group.ids, decision: .applied)
                }
                .buttonStyle(.doodle(.ghost))
                .accessibilityLabel(String(localized: "套用「\(name)」的 \(group.events.count) 筆"))
            }
            ForEach(group.events, id: \.id) { event in
                eventRow(event)
            }
            DoodleDashedLine()
        }
    }

    private func eventRow(_ event: StarEvent) -> some View {
        let delta = event.kind == .bonusSet
            ? String(localized: "全勤獎勵 \(event.amount ?? 0) 顆")
            : String(localized: "\(UnexplainedStarCard.signedDelta(event.dCur)) 顆")
        return HStack(spacing: 6) {
            Text(delta)
                .parentFont(.doodleBody(13))
                .parentInk()
            Text(FamilyMembersView.dateText(event.at))
                .parentFont(.doodleBody(12))
                .parentInkSoft()
            Spacer(minLength: 0)
            Text(byLabel(event.by))
                .parentFont(.doodleBody(12))
                .parentInkSoft()
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - 5. §4.3 夾到 0 的一次性橫幅

    private func clampBanner(_ entry: DeletionLogEntry) -> some View {
        let name = UUID(uuidString: entry.entityId).flatMap { child($0)?.name }
            ?? String(localized: "小孩")
        return HStack(alignment: .center, spacing: 8) {
            cardHeader(icon: "star.slash.fill",
                       fill: theme.orange.opacity(0.45),
                       title: String(localized: "「\(name)」的星星不足以扣完全部變動，已從 0 顆起算。"))
            Button {
                syncService.dismissClampAlert(entry)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .parentInkSoft()
                    .frame(width: 32, height: 32)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "關閉"))
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle(background: theme.cream)
        .doodleShadowOffsetPadding()
    }

    // MARK: - 共用

    private func cardHeader(icon: String, fill: Color, title: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            // PR7 驗收建議 7：合併後的標頭不要先念出 SF Symbol 的名稱。
            DoodleIconBadge(systemName: icon, tint: theme.ink, fill: fill, size: 36)
                .accessibilityHidden(true)
            Text(title)
                .parentFont(.doodleHandwrite(15))
                .parentInk()
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private func child(_ id: UUID) -> UserProfile? {
        // 1.17.6 C-P1-2：同 id 多列（合併後的孤兒列）時取目前的那一列。
        allProfiles.filter { $0.role == .child }.liveRow(id: id)
    }

    private func byLabel(_ by: String) -> String {
        if by == StarEvent.creatorAuthor { return String(localized: "這支手機") }
        return FamilyRoster(syncService.creatorRoster).member(memberId: by)?.label
            ?? String(localized: "另一位家長")
    }

    private func pinSubtitle(for action: CardAction) -> String {
        switch action {
        case .legacy(_, let name, _), .unexplainedAdd(_, let name), .unexplainedAdopt(_, let name):
            return String(localized: "調整「\(name)」的星星需要家長同意，請輸入家長 PIN。")
        case .oldGeneration:
            return String(localized: "決定這些星星變動需要家長同意，請輸入家長 PIN。")
        }
    }

    // MARK: - 動作（PIN 通過之後）

    private func perform(_ action: CardAction, proof: ParentPINProof) {
        switch action {
        case .legacy(let childId, _, let choice):
            if syncService.resolveLegacyOverwrite(childId: childId, code: familyCode,
                                                  choice: choice, proof: proof) {
                triggerSync()
            }
        case .unexplainedAdd(let childId, _):
            if syncService.addUnexplainedDiffToFamily(childId: childId, code: familyCode,
                                                      profiles: allProfiles, proof: proof) {
                triggerSync()
            }
        case .unexplainedAdopt(let childId, _):
            _ = syncService.adoptCanonicalStars(childId: childId, code: familyCode,
                                                profiles: allProfiles, context: modelContext,
                                                proof: proof)
        case .oldGeneration(let ids, let decision):
            if syncService.recordOldGenerationDecision(ids: ids, decision: decision, proof: proof) {
                triggerSync()
            }
        }
        reload()
    }

    private func triggerSync() {
        guard let family = families.primary else { return }
        syncService.sync(family: family, profiles: allProfiles, context: modelContext)
    }

    private func reload() {
        guard !familyCode.isEmpty else {
            legacyEntries = []
            visibleDiffs = []
            starAnchors = [:]
            siblingWriterKnown = false
            return
        }
        legacyEntries = LegacyOverwriteStore.load(code: familyCode).children
            .compactMap { key, entry in UUID(uuidString: key).map { LegacyItem(childId: $0, entry: entry) } }
            .sorted { ExtBinary.less($0.childId, $1.childId) }
        visibleDiffs = UnexplainedStarCard.visibleDiffs(UnexplainedStarStore.load(code: familyCode),
                                                        now: Date())
        starAnchors = SelfWrittenStars.load(code: familyCode)
        siblingWriterKnown = StarSiblingWriters.isKnown(code: familyCode)
    }
}
