import SwiftData
import SwiftUI

/// 1.17 §3.4／§3.5「家庭成員」——建立者裝置上的名單頁（SYNC_PR7_DESIGN.md §1.1）。
///
/// 資料來源：`CloudKitSyncService.creatorRoster`（最近一次成功寫出去的 `extRosterJSON`）。
/// **開關關閉時看不到這一頁**：設定頁的入口掛在 `creatorRoster != nil`，而它只有建立者
/// 路線的 `noteCreatorRound` 會設。
///
/// 每一個會改名單的動作（允許／不允許／移除／重新允許）都走
/// `ParentPINGateSheet` → `ParentPINProof` → `enqueueRosterDecision`（記憶體佇列）→
/// 立刻 `sync(...)`；下一輪建立者發布把決定寫進 `extRosterJSON`，寫入成功佇列才出清，
/// 失敗保留、列上顯示「還沒送出」。
struct FamilyMembersView: View {

    @Environment(\.modelContext) private var modelContext
    @Environment(\.doodleTheme) private var theme
    @Query private var families: [Family]
    @Query private var allProfiles: [UserProfile]
    @AppStorage("familyCode") private var familyCode: String = ""

    private var syncService: CloudKitSyncService { .shared }

    /// 要先過家長 PIN 的決定。
    private struct PendingDecision: Identifiable {
        let decision: FamilyRoster.Decision
        let member: FamilyRosterPayload.Member

        var id: String { "\(decision.status)-\(member.memberId)" }
    }

    @State private var pendingDecision: PendingDecision?
    /// §3.5：移除前的確認頁（照實寫「不收回讀取權」），確認後才進 PIN。
    @State private var memberToRemove: FamilyRosterPayload.Member?

    private var roster: FamilyRoster { FamilyRoster(syncService.creatorRoster) }

    private var pendingMembers: [FamilyRosterPayload.Member] {
        roster.members.filter { $0.status == MemberRosterStatus.pending }
            .sorted { $0.firstSeenAt < $1.firstSeenAt }
    }

    private var activeMembers: [FamilyRosterPayload.Member] {
        roster.members.filter { $0.status == MemberRosterStatus.active }
            .sorted { ($0.lastSeenAt ?? $0.firstSeenAt) > ($1.lastSeenAt ?? $1.firstSeenAt) }
    }

    private var removedMembers: [FamilyRosterPayload.Member] {
        roster.members.filter { $0.status == MemberRosterStatus.removed }
            .sorted { ($0.decidedAt ?? $0.firstSeenAt) > ($1.decidedAt ?? $1.firstSeenAt) }
    }

    /// §3.5「久未同步」：記錄已不在、或超過 30 天沒看到。
    private var staleMemberIds: Set<String> {
        Set(roster.staleMembers(now: Date()).map(\.memberId))
    }

    /// 1.17.1 第二輪（M12）：記錄超過 60 天沒更新——合併關卡 (d) 只收星星、不再合併那台的內容（`.staleContent`）。
    private var staleContentMemberIds: Set<String> {
        Set(roster.staleContentMembers(now: Date()).map(\.memberId))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                intro

                // §3.4：查詢被截斷（不明要求 ≥ 上限）→ 代碼可能外流，7 天內提示。
                if MemberDiscoveryThrottle.codeMayHaveLeaked(code: familyCode) {
                    leakNoticeCard
                }

                // §3.2 (b)（PR7 驗收必修 6）：有成員的版本比這台新 → 只略過那幾位、提示更新這台。
                if syncService.creatorMembersNeedingUpgrade > 0 {
                    warningCard(TwoWaySyncNoticeText.membersNeedUpgrade(syncService.creatorMembersNeedingUpgrade))
                }

                ForEach(pendingMembers, id: \.memberId) { member in
                    pendingCard(member)
                }

                if !activeMembers.isEmpty {
                    Text("已允許的成員")
                        .parentFont(.doodleTitle(17))
                        .parentInk()
                        .padding(.top, 4)
                    ForEach(activeMembers, id: \.memberId) { member in
                        activeCard(member)
                    }
                }

                if !removedMembers.isEmpty {
                    removedSection
                }

                footer
            }
            .padding(20)
        }
        .background { DoodlePaperBackground() }
        .navigationTitle("家庭成員")
        .navigationBarTitleDisplayMode(.inline)
        .parentToolbarBackground()
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text("家庭成員")
                    .parentFont(.doodleTitle(20))
                    .parentInk()
            }
        }
        .parentTint()
        .onAppear {
            // §3.4「建立者打開設定頁的家庭成員」＝一定查（不受 10 分鐘節流）；
            // 開關關閉時到不了這一頁，這兩行沒有機會多打任何 CloudKit。
            syncService.requestMemberDiscovery(.memberScreen)
            triggerSync()
        }
        .sheet(item: $pendingDecision) { pending in
            if let family = families.primary {
                ParentPINGateSheet(
                    family: family,
                    subtitle: Self.pinSubtitle(for: pending.decision, label: displayLabel(pending.member)),
                    onVerified: {},
                    onVerifiedProof: { proof in apply(pending, proof: proof) }
                )
            }
        }
        .alert("移除成員", isPresented: Binding(
            get: { memberToRemove != nil },
            set: { if !$0 { memberToRemove = nil } }
        ), presenting: memberToRemove) { member in
            Button("取消", role: .cancel) { memberToRemove = nil }
            Button("移除成員", role: .destructive) {
                memberToRemove = nil
                pendingDecision = PendingDecision(decision: .remove, member: member)
            }
        } message: { member in
            // §3.5 鐵則：照實寫「移除並不會收回讀取權」。
            Text("移除後，這支手機不再採納「\(displayLabel(member))」的修改，對方的裝置會顯示已被移出。移除並不會收回讀取權：知道家庭代碼的人仍然讀得到家庭資料。更換代碼的功能會在之後的版本提供。")
        }
    }

    // MARK: - 區塊

    private var intro: some View {
        // 鐵則 3：延遲照 §3.3 寫「幾分鐘到幾小時」，不寫「即時」。
        Text("用家庭代碼加入、且已更新到 1.17 的家長裝置會出現在這裡。允許之後，那台的修改會在這支手機合併後發布給全家。合併通常在幾分鐘到幾小時內完成，取決於兩邊何時打開 App。")
            .parentFont(.doodleBody(14))
            .parentInkSoft()
            .fixedSize(horizontal: false, vertical: true)
    }

    private var leakNoticeCard: some View {
        warningCard(String(localized: "有很多不明的加入要求，家庭代碼可能已經外流。你可以不允許陌生的要求；換代碼的功能會在之後的版本提供。"))
    }

    private func warningCard(_ text: String) -> some View {
        Label {
            Text(text)
                .parentFont(.doodleBody(13))
                .foregroundStyle(theme.orangeText)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(theme.orangeText)
                .accessibilityHidden(true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle(background: theme.orange.opacity(0.18))
        .doodleShadowOffsetPadding()
        .accessibilityElement(children: .combine)
    }

    /// §3.4 核准卡：label、首次出現、風險說明、［允許］［不允許］（都要 PIN）。
    private func pendingCard(_ member: FamilyRosterPayload.Member) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                DoodleIconBadge(systemName: "person.badge.clock.fill", tint: theme.ink,
                                fill: theme.orange.opacity(0.45), size: 36)
                    .accessibilityHidden(true)   // PR7 驗收建議 7：不念 SF Symbol 名稱
                VStack(alignment: .leading, spacing: 2) {
                    Text("「\(displayLabel(member))」想同步修改")
                        .parentFont(.doodleHandwrite(16))
                        .parentInk()
                        .fixedSize(horizontal: false, vertical: true)
                    Text("首次出現：\(Self.dateText(member.firstSeenAt))")
                        .parentFont(.doodleBody(12))
                        .parentInkSoft()
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 0)
            }

            // Austin 決定 2 的照實陳述：核准之後的權限範圍。
            Text("允許之後，這位成員就能修改與刪除全家的資料（家庭本身除外）。")
                .parentFont(.doodleBody(13))
                .parentInk()
                .fixedSize(horizontal: false, vertical: true)

            pendingDecisionNote(member)

            HStack(spacing: 10) {
                Button {
                    pendingDecision = PendingDecision(decision: .allow, member: member)
                } label: {
                    Text("允許").frame(maxWidth: .infinity)
                }
                .buttonStyle(.doodle(.primary, fullWidth: true))

                Button {
                    pendingDecision = PendingDecision(decision: .deny, member: member)
                } label: {
                    Text("不允許").frame(maxWidth: .infinity)
                }
                .buttonStyle(.doodle(.ghost, fullWidth: true))
            }
            .disabled(syncService.hasPendingRosterDecision(memberId: member.memberId))
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle(background: theme.cream)
        .doodleShadowOffsetPadding()
    }

    /// active 列：label、上次合併、狀態徽章、［移除］。
    private func activeCard(_ member: FamilyRosterPayload.Member) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                DoodleIconBadge(systemName: "person.fill.checkmark", tint: theme.ink,
                                fill: theme.green.opacity(0.5), size: 36)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(displayLabel(member))
                        .parentFont(.doodleHandwrite(16))
                        .parentInk()
                        .lineLimit(2)
                    if let merged = member.lastMergedAt {
                        Text("上次合併：\(Self.dateText(merged))")
                            .parentFont(.doodleBody(12))
                            .parentInkSoft()
                    } else {
                        Text("還沒合併過")
                            .parentFont(.doodleBody(12))
                            .parentInkSoft()
                    }
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 8)
                Button {
                    memberToRemove = member
                } label: {
                    Image(systemName: "person.fill.xmark")
                        .font(.subheadline.weight(.semibold))
                        .parentInkSoft()
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                // PR7 驗收建議 7：［移除］是獨立的按鈕（不再被整列合併吃掉），念出是移除誰。
                .accessibilityLabel(String(localized: "移除成員"))
                .accessibilityValue(displayLabel(member))
            }

            // 狀態徽章與說明合成一句（「久未同步」「記錄已不在…」），和上面的名字分開念。
            // 沒有徽章時整塊不長（不多一格間距）；有的話內層間距和外層一樣，版面不變。
            if member.missingSince != nil || staleMemberIds.contains(member.memberId) {
                VStack(alignment: .leading, spacing: 8) {
                    if member.missingSince != nil {
                        badge(text: String(localized: "記錄已不在"))
                        Text("這位成員可能已離開、換了 Apple ID 或刪除了 App。你可以把他移除。")
                            .parentFont(.doodleBody(12))
                            .parentInkSoft()
                            .fixedSize(horizontal: false, vertical: true)
                    } else if staleContentMemberIds.contains(member.memberId) {
                        badge(text: String(localized: "超過 60 天沒同步"))
                        Text("這台超過 60 天沒有傳回修改，之前的修改不會再合併進家庭資料（星星照常）。請在那台打開點點任務同步一次。")
                            .parentFont(.doodleBody(12))
                            .parentInkSoft()
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        badge(text: String(localized: "久未同步"))
                    }
                }
                .accessibilityElement(children: .combine)
            }

            pendingDecisionNote(member)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle(background: theme.paper)
        .doodleShadowOffsetPadding()
    }

    private var removedSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            // dot-key：「已移除」已被旅行共享（參與者狀態）用走，ja 譯不同（外したメンバー）。
            Text(String(localized: "familyMembers.removed.header", defaultValue: "已移除"))
                .parentFont(.doodleTitle(17))
                .parentInk()
                .padding(.top, 4)
            ForEach(removedMembers, id: \.memberId) { member in
                removedCard(member)
            }
        }
    }

    private func removedCard(_ member: FamilyRosterPayload.Member) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                DoodleIconBadge(systemName: "person.fill.xmark", tint: theme.ink,
                                fill: theme.paper, size: 32)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(displayLabel(member))
                        .parentFont(.doodleHandwrite(15))
                        .parentInk()
                        .lineLimit(2)
                    if let decidedAt = member.decidedAt {
                        Text(Self.dateText(decidedAt))
                            .parentFont(.doodleBody(12))
                            .parentInkSoft()
                    }
                }
                Spacer(minLength: 8)
                Button {
                    pendingDecision = PendingDecision(decision: .reallow, member: member)
                } label: {
                    Text("重新允許")
                }
                .buttonStyle(.doodle(.ghost))
                .disabled(syncService.hasPendingRosterDecision(memberId: member.memberId))
            }
            Text("重新允許後，「\(displayLabel(member))」會回到等待允許的狀態，重新走一次核准。")
                .parentFont(.doodleBody(12))
                .parentInkSoft()
                .fixedSize(horizontal: false, vertical: true)
            // 1.17.1 第二輪 L3：移除時那台的成員記錄已經刪掉，重新允許之後那台要再做一次 §6 第一次加入的檢視。
            Text(Self.reallowRedoesFirstReview)
                .parentFont(.doodleBody(12))
                .parentInkSoft()
                .fixedSize(horizontal: false, vertical: true)
            pendingDecisionNote(member)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .opacity(0.75)
        .doodleCardStyle(background: theme.paper)
        .doodleShadowOffsetPadding()
    }

    /// 佇列裡有這位成員的決定＝已收下、還沒隨發布寫出去（App 被殺掉就要重按，§3.4）。
    @ViewBuilder
    private func pendingDecisionNote(_ member: FamilyRosterPayload.Member) -> some View {
        if syncService.hasPendingRosterDecision(memberId: member.memberId) {
            Label {
                Text("這個決定還沒送出，下次同步時會再試一次。")
                    .parentFont(.doodleBody(12))
                    .parentInkSoft()
            } icon: {
                Image(systemName: "clock.arrow.2.circlepath")
                    .font(.caption)
                    .parentInkSoft()
            }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            // F9：發現查詢失敗（索引沒部署、離線）時使用者才看得到原因。
            if MemberDiscoveryThrottle.load(code: familyCode).lastFailure != nil {
                Text("找不到新成員：雲端查詢暫時失敗。")
                    .parentFont(.doodleBody(12))
                    .parentInkSoft()
            }
            Text("移除成員不會收回讀取權：知道家庭代碼的人仍然讀得到家庭資料。")
                .parentFont(.doodleBody(12))
                .parentInkSoft()
            // §5：F14／F23 的隱私照實說明頁。
            NavigationLink {
                FamilySyncPrivacyView()
            } label: {
                Text("關於家庭同步資料")
                    .parentFont(.doodleBody(12))
                    .underline()
                    .parentInkSoft()
            }
            .buttonStyle(.plain)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, 6)
    }

    private func badge(text: String) -> some View {
        Text(text)
            .parentFont(.doodleBody(11))
            .foregroundStyle(theme.orangeText)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(Capsule().fill(theme.orange.opacity(0.25)))
    }

    // MARK: - 動作

    /// PIN 通過（`proof` 只有 `ParentPINGateSheet` 鑄造得出來）→ 進佇列 → 立刻同步。
    private func apply(_ pending: PendingDecision, proof: ParentPINProof) {
        syncService.enqueueRosterDecision(pending.decision, memberId: pending.member.memberId, proof: proof)
        triggerSync()
    }

    private func triggerSync() {
        guard let family = families.primary else { return }
        syncService.sync(family: family, profiles: allProfiles, context: modelContext)
    }

    // MARK: - 文案

    private func displayLabel(_ member: FamilyRosterPayload.Member) -> String {
        guard let label = member.label, !label.isEmpty else {
            return String(localized: "未命名的裝置")
        }
        return label
    }

    static func dateText(_ date: Date) -> String {
        date.formatted(.dateTime.month().day().hour().minute())
    }

    /// 1.17.1 第二輪 L3：被移除的成員記錄已經刪掉，重新允許之後那台裝置會重做一次第一次加入的檢視（§6）。
    static var reallowRedoesFirstReview: String {
        String(localized: "那台裝置之後要再做一次第一次加入時的檢視，重新確認那台裝置上的星星。")
    }

    static func pinSubtitle(for decision: FamilyRoster.Decision, label: String) -> String {
        switch decision {
        case .reallow:
            // L3：確認頁補一句「那台要重做第一次加入的檢視」。
            return String(localized: "允許「\(label)」加入同步需要家長同意，請輸入家長 PIN。") + "\n" + reallowRedoesFirstReview
        case .allow:
            return String(localized: "允許「\(label)」加入同步需要家長同意，請輸入家長 PIN。")
        case .deny:
            return String(localized: "決定「\(label)」的加入要求需要家長同意，請輸入家長 PIN。")
        case .remove:
            return String(localized: "移除「\(label)」需要家長同意，請輸入家長 PIN。")
        }
    }
}
