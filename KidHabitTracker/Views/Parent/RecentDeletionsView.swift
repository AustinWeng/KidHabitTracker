import SwiftData
import SwiftUI

/// 1.17 §5.3／§5.4「最近刪除（30 天）」——建立者裝置上成員發起的刪除清單（SYNC_PR6B_DESIGN.md §8.2）。
///
/// 每一列：種類、標題、刪除者暱稱、時間；右側依狀態是［復原］、［撤銷］（延遲中，顯示剩餘時間）、
/// 「等你決定」（跳總覽卡片）或反灰說明（完整資料在哪台、已決定、已超過 30 天）。
/// 復原與撤銷都先過家長 PIN（`ParentPINGateSheet`），拿到憑證才呼叫模型；按鈕按下立刻 disable，
/// 失敗顯示錯誤、不自動重試。文案在 PR7 打磨，這裡求準確。
struct RecentDeletionsView: View {

    @State private var model: RecentDeletionsModel

    init(model: @autoclosure () -> RecentDeletionsModel) {
        _model = State(wrappedValue: model())
    }

    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var modelContext
    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var parentStyle
    @Query private var families: [Family]
    @Query private var allProfiles: [UserProfile]

    private var syncService: CloudKitSyncService { .shared }

    private enum PendingAction: Identifiable {
        case restore(RecentDeletionRow)
        case revoke(RecentDeletionRow)

        var id: String {
            switch self {
            case .restore(let row): return "restore-\(row.id)"
            case .revoke(let row): return "revoke-\(row.id)"
            }
        }

        var row: RecentDeletionRow {
            switch self {
            case .restore(let row), .revoke(let row): return row
            }
        }
    }

    @State private var pendingAction: PendingAction?
    @State private var busyRowIds: Set<String> = []
    @State private var errorMessage: String?
    @State private var noticeMessage: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                intro

                if model.rows.isEmpty {
                    emptyCard
                } else {
                    ForEach(model.rows) { row in
                        rowCard(row)
                    }
                }

                footer
            }
            .padding(20)
        }
        .background { DoodlePaperBackground() }
        .navigationTitle("最近刪除")
        .navigationBarTitleDisplayMode(.inline)
        .parentToolbarBackground()
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text("最近刪除")
                    .parentFont(.doodleTitle(20))
                    .parentInk()
            }
        }
        .parentTint()
        .onAppear { reload() }
        .onChange(of: syncService.lastSyncTime) { _, _ in reload() }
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
        .alert("無法完成", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("好", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
        .alert("已復原", isPresented: Binding(
            get: { noticeMessage != nil },
            set: { if !$0 { noticeMessage = nil } }
        )) {
            Button("好", role: .cancel) { noticeMessage = nil }
        } message: {
            Text(noticeMessage ?? "")
        }
    }

    // MARK: - 區塊

    private var intro: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("另一位家長刪除的項目會先留在這裡 30 天。復原後會回到全家的裝置；小孩的日記不在同步範圍內，復原小孩救不回日記。")
                .parentFont(.doodleBody(14))
                .parentInkSoft()
            // PR7 B5-2（§5.5 緩解 4）：最近 30 天偵測過舊版寫入者——刪除發布後那台會立刻硬刪。
            if hasLegacyDevice {
                Label {
                    Text(Self.legacyDeviceWarning(name: legacyDeviceName))
                        .parentFont(.doodleBody(13))
                        .foregroundStyle(theme.orangeText)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(theme.orangeText)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.orange.opacity(0.18), in: RoundedRectangle(cornerRadius: 10))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    /// PR7 B5-2：最近 30 天偵測過「建立者 Apple ID 上的舊版裝置」寫過這個家庭。
    private var hasLegacyDevice: Bool {
        syncService.creatorLegacyOverwrite != nil
            || LegacyOverwriteStore.hasRecentDetection(code: model.code)
    }

    /// 顯示名（1.16 的 deviceName 是識別碼，`displayName` 會把 UUID 形狀的濾掉）。
    private var legacyDeviceName: String? {
        LegacyOverwriteStore.displayName(syncService.creatorLegacyOverwrite?.deviceName)
            ?? LegacyOverwriteStore.recentWriterName(code: model.code)
    }

    /// 有名字講名字，沒有（或只是識別碼）就講一般形。
    static func legacyDeviceWarning(name: String?) -> String {
        if let name {
            return String(localized: "「\(name)」還是舊版的點點任務。小孩的刪除發布之後，那台會立刻永久刪除，包括日記。")
        }
        return String(localized: "家裡有裝置還是舊版的點點任務。小孩的刪除發布之後，那台會立刻永久刪除，包括日記。")
    }

    private var emptyCard: some View {
        Text("最近 30 天沒有另一位家長刪除的項目。")
            .parentFont(.doodleBody(15))
            .parentInk()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .doodleCardStyle(background: theme.paper)
            .doodleShadowOffsetPadding()
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("完整資料只存在偵測到刪除的那台裝置，30 天後自動清除。")
            // 實測前必修 B：「完整資料存在『X』」的 X 是各台自己取的名字（不再寫真實裝置名）；沒取就是
            // 「另一台家長裝置」——告訴家長到哪裡取名（路徑＝設定頁實際的區塊與列）。
            Text(CreatorDeviceNameText.recentDeletionsHint)
            Text("延遲發布中的小孩會在期限到了之後才從全家刪除；期限內可以撤銷。")
            // PR7 §5：F23 照實寫——星星三數字暫留雲端（決定前＋刪除後最多 30 天）。
            Text("等待決定與剛刪除的小孩，星星數字會暫留在雲端記錄上（最多 30 天），復原時才不會從 0 顆開始。")
        }
        .parentFont(.doodleBody(12))
        .parentInkSoft()
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, 6)
    }

    private func rowCard(_ row: RecentDeletionRow) -> some View {
        HStack(alignment: .top, spacing: 12) {
            DoodleIconBadge(systemName: Self.icon(for: row.kind), tint: theme.ink,
                            fill: row.isDimmed ? theme.paper : theme.blue.opacity(0.45), size: 36)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(Self.kindLabel(for: row.kind))
                        .parentFont(.doodleBody(11))
                        .parentInkSoft()
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(theme.cream))
                    Text(row.entry.title ?? String(localized: "（沒有名稱）"))
                        .parentFont(.doodleHandwrite(16))
                        .parentInk()
                        .lineLimit(2)
                }
                Text(subtitle(for: row))
                    .parentFont(.doodleBody(12))
                    .parentInkSoft()
                    .fixedSize(horizontal: false, vertical: true)
                statusLine(for: row)
            }
            Spacer(minLength: 8)
            trailing(for: row)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .opacity(row.isDimmed ? 0.55 : 1)
        .doodleCardStyle(background: row.isDimmed ? theme.paper : theme.cream)
        .doodleShadowOffsetPadding()
    }

    /// 「媽媽的 iPhone · 9/22 08:12」；沒有暱稱就是「另一位家長」。
    private func subtitle(for row: RecentDeletionRow) -> String {
        let who = row.entry.byLabel ?? String(localized: "另一位家長")
        let when = row.deletedAt.formatted(.dateTime.month().day().hour().minute())
        return "\(who) · \(when)"
    }

    @ViewBuilder
    private func statusLine(for row: RecentDeletionRow) -> some View {
        switch row.state {
        case .held(let held):
            Text(Self.heldText(held, now: Date()))
                .parentFont(.doodleBody(12))
                .foregroundStyle(theme.orangeText)
            if hasLegacyDevice {
                Text("有舊版裝置，發布後會立刻永久刪除。")
                    .parentFont(.doodleBody(12))
                    .foregroundStyle(theme.orangeText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .heldLocallyDeleted(let held):
            // PR7 B5-3：建立者自己在這台刪了延遲中的小孩——沒有東西可撤銷，只說明狀態。
            Text("這台已刪除；到期後將從全家刪除。")
                .parentFont(.doodleBody(12))
                .foregroundStyle(theme.orangeText)
                .fixedSize(horizontal: false, vertical: true)
            Text(Self.heldText(held, now: Date()))
                .parentFont(.doodleBody(12))
                .parentInkSoft()
        case .awaiting:
            Text("這台正在等你決定：到總覽的卡片上選「保留」或「刪除」。")
                .parentFont(.doodleBody(12))
                .parentInkSoft()
                .fixedSize(horizontal: false, vertical: true)
        case .restorable:
            // 家長按過［刪除］的仍可復原（30 天內）：把決定寫在說明裡。
            if row.entry.decision == DeletionDecision.deleted.rawValue {
                Text(Self.decisionText(.deleted, at: row.entry.publishedAt ?? row.deletedAt))
                    .parentFont(.doodleBody(12))
                    .parentInkSoft()
            }
            if row.isChild {
                Text("復原小孩會找回他的任務、成長紀錄與星星；日記救不回來。")
                    .parentFont(.doodleBody(12))
                    .parentInkSoft()
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .decided(let decision, let at):
            Text(Self.decisionText(decision, at: at))
                .parentFont(.doodleBody(12))
                .parentInkSoft()
        case .onAnotherDevice(let name):
            // PR7 B5-1：顯示名（`vaultDeviceName`＝那台自己取的「這台裝置的名稱」，實測前必修 B）；
            // 那台沒取名或舊資料沒記錄 → 一般形，不顯示識別碼。舊資料已寫的名字照常顯示。
            if let name {
                Text("完整資料存在「\(name)」，請在那台裝置復原。")
                    .parentFont(.doodleBody(12))
                    .parentInkSoft()
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("完整資料存在另一台家長裝置，請在那台裝置復原。")
                    .parentFont(.doodleBody(12))
                    .parentInkSoft()
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .unavailable:
            Text("完整資料已不在這台裝置。")
                .parentFont(.doodleBody(12))
                .parentInkSoft()
        case .expired:
            Text("已超過 30 天，無法復原。")
                .parentFont(.doodleBody(12))
                .parentInkSoft()
        }
    }

    @ViewBuilder
    private func trailing(for row: RecentDeletionRow) -> some View {
        let busy = busyRowIds.contains(row.id)
        switch row.state {
        case .restorable:
            Button {
                pendingAction = .restore(row)
            } label: {
                Text("復原")
            }
            .buttonStyle(.doodle(.primary))
            .disabled(busy)
        case .held:
            Button {
                pendingAction = .revoke(row)
            } label: {
                Text("撤銷")
            }
            .buttonStyle(.doodle(.ghost))
            .disabled(busy)
        case .awaiting:
            Button {
                appState.selectedParentTab = 0
            } label: {
                HStack(spacing: 4) {
                    Text("等你決定")
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.bold))
                }
            }
            .buttonStyle(.doodle(.ghost))
        case .heldLocallyDeleted, .decided, .onAnotherDevice, .unavailable, .expired:
            EmptyView()
        }
    }

    // MARK: - 動作

    private func reload() {
        // PR7 B5-3：帶上本機現存的小孩，held 而已被這台刪掉的列改成「這台已刪除」。
        model.reload(published: syncService.creatorDeletionLog,
                     localChildIds: Set(allProfiles.filter { $0.role == .child }.map(\.id)))
    }

    private func pinSubtitle(for action: PendingAction) -> String {
        switch action {
        case .restore:
            return String(localized: "復原刪除的項目需要家長同意，請輸入家長 PIN。")
        case .revoke:
            return String(localized: "撤銷這次刪除需要家長同意，請輸入家長 PIN。")
        }
    }

    private func perform(_ action: PendingAction, proof: ParentPINProof) {
        guard let family = families.primary else { return }
        let row = action.row
        busyRowIds.insert(row.id)
        defer { busyRowIds.remove(row.id) }
        do {
            switch action {
            case .restore:
                let outcome = try model.restore(row, family: family, context: modelContext, proof: proof)
                if outcome == .alreadyAlive {
                    noticeMessage = String(localized: "這個項目已經在了，不需要復原。")
                }
            case .revoke:
                guard try model.revoke(row, family: family, context: modelContext, proof: proof) else {
                    errorMessage = RecentDeletionError.notHeld.errorDescription
                    reload()
                    return
                }
            }
        } catch {
            errorMessage = error.localizedDescription
            reload()
            return
        }
        reload()
        syncService.sync(family: family, profiles: allProfiles, context: modelContext)
    }

    // MARK: - 文案

    /// 種類的單數標籤。用獨立的 key：「任務」「獎勵」等既有字串是分頁名（複數）。
    static func kindLabel(for kind: Tombstone.Kind?) -> String {
        switch kind {
        case .template: return String(localized: "recentDeletions.kind.template", defaultValue: "任務")
        case .reward: return String(localized: "recentDeletions.kind.reward", defaultValue: "獎勵")
        case .profile: return String(localized: "recentDeletions.kind.profile", defaultValue: "小孩")
        case .assignment: return String(localized: "recentDeletions.kind.assignment", defaultValue: "指派")
        case .level: return String(localized: "recentDeletions.kind.level", defaultValue: "等級")
        case .growth: return String(localized: "recentDeletions.kind.growth", defaultValue: "成長紀錄")
        case .penalty: return String(localized: "recentDeletions.kind.penalty", defaultValue: "約定")
        case nil: return String(localized: "recentDeletions.kind.unknown", defaultValue: "項目")
        }
    }

    static func icon(for kind: Tombstone.Kind?) -> String {
        switch kind {
        case .template: return "checklist"
        case .reward: return "gift.fill"
        case .profile: return "person.fill"
        case .assignment: return "person.crop.circle.badge.checkmark"
        case .level: return "leaf.fill"
        case .growth: return "ruler.fill"
        case .penalty: return "hand.raised.fill"
        case nil: return "trash"
        }
    }

    /// 「延遲發布中（剩 18 小時）」；不到一小時就寫分鐘。
    static func heldText(_ held: HeldTombstone, now: Date) -> String {
        let remaining = held.heldUntil.timeIntervalSince(now)
        if remaining >= 3_600 {
            let hours = Int((remaining / 3_600).rounded(.up))
            return String(localized: "延遲發布中（剩 \(hours) 小時）")
        }
        let minutes = max(1, Int((remaining / 60).rounded(.up)))
        return String(localized: "延遲發布中（剩 \(minutes) 分鐘）")
    }

    static func decisionText(_ decision: DeletionDecision, at date: Date) -> String {
        let when = date.formatted(.dateTime.month().day())
        switch decision {
        case .kept: return String(localized: "已保留 \(when)")
        case .restored: return String(localized: "已復原 \(when)")
        case .revoked: return String(localized: "已撤銷 \(when)")
        case .deleted: return String(localized: "已確認刪除 \(when)")
        }
    }
}
