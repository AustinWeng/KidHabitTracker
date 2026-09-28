import SwiftData
import SwiftUI

// MARK: - 旅行回憶共享詳情頁（1.16 PR2-U）
//
// 設定頁「共享狀態」列與旅行頁狀態列「打開設定」都 push 到這裡：
//   * 狀態卡：角色、階段（含「第 k／n 張」）、參與者數、最後同步時間
//   * 參與者列表：建立者／我 標記；owner 對非自己的參與者可「移除」（confirmationDialog）
//   * 「重新同步」按鈕（syncing 中停用）
//   * 錯誤卡：TravelShareError.localizedTitle／localizedHint
//   * footer：照片存在建立共享那位家長的 iCloud；換家庭代碼後以新增方式推進新家庭；
//     我們不會存取你的旅行資料
// 只透過 TravelShareStatus.shared 讀狀態、TravelShareEngine.shared 觸發動作。

struct TravelShareDetailView: View {
    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var parentStyle
    /// 1.17 第 5 批：B／C 的「移除」是危險色組的小膠囊鈕（沒有墨框）。
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @AppStorage("familyCode") private var familyCode: String = ""
    @AppStorage(TravelShareSettings.iCloudSyncKey) private var iCloudSyncEnabled = true
    @AppStorage(TravelShareSettings.enabledKey) private var travelShareEnabled = true
    /// 說明卡旗標：確認前「重新同步」改成先呈現說明卡（決策 (a)：引擎在確認前不跑）。
    @AppStorage(TravelShareSettings.introShownKey) private var introShown = false

    @State private var participants: [TravelShareParticipant] = []
    @State private var isLoadingParticipants = false
    @State private var participantToRemove: TravelShareParticipant?
    @State private var removeError: String?
    @State private var isSyncing = false
    @State private var counter = TravelShareProgressCounter()
    @State private var introStats: (count: Int, megabytes: Int)?

    private struct Snapshot: Equatable {
        let phase: TravelSharePhase
        let pendingUpload: Int
        let pendingDownload: Int
        let waitingForWiFi: Bool
    }

    private var snapshot: Snapshot {
        let status = TravelShareStatus.shared
        return Snapshot(
            phase: status.phase,
            pendingUpload: status.pendingUploadCount,
            pendingDownload: status.pendingDownloadCount,
            waitingForWiFi: status.isWaitingForWiFi
        )
    }

    private var isFeatureOn: Bool { iCloudSyncEnabled && travelShareEnabled }

    /// 「狀態」行：停用／等待確認說明卡／等待 Wi-Fi／階段文案。
    private func statusText(_ current: Snapshot) -> String {
        guard isFeatureOn else { return String(localized: "同步已停用") }
        guard introShown else { return TravelShareUIText.waitingForIntroText }
        if current.phase == .idle, current.waitingForWiFi { return TravelShareUIText.waitingForWiFiText }
        return TravelShareUIText.phaseText(current.phase, counter: counter)
    }

    var body: some View {
        let status = TravelShareStatus.shared
        let current = snapshot
        List {
            statusSection(status: status, phase: current.phase)
            participantsSection(status: status)
            actionsSection(phase: current.phase)
            if case .error(let error) = current.phase {
                errorSection(error)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background { DoodlePaperBackground() }
        .navigationTitle("旅行回憶共享")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .parentToolbarBackground()
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                DoodleNavCircleButton(systemName: "chevron.left", accessibility: String(localized: "返回")) {
                    dismiss()
                }
            }
            ToolbarItem(placement: .principal) {
                Text("旅行回憶共享")
                    .parentFont(.doodleTitle(20))
                    .parentInk()
            }
        }
        .parentTint()
        .confirmationDialog(
            "移除這位參與者？",
            isPresented: Binding(
                get: { participantToRemove != nil },
                set: { if !$0 { participantToRemove = nil } }
            ),
            titleVisibility: .visible,
            presenting: participantToRemove
        ) { participant in
            Button("移除", role: .destructive) { remove(participant) }
            Button("取消", role: .cancel) { participantToRemove = nil }
        } message: { _ in
            Text("對方將看不到旅行回憶，也不能再新增；重新輸入家庭代碼可以再加入。")
        }
        .alert("無法移除參與者", isPresented: Binding(
            get: { removeError != nil },
            set: { if !$0 { removeError = nil } }
        )) {
            Button("好", role: .cancel) { removeError = nil }
        } message: {
            Text(removeError ?? "")
        }
        .sheet(isPresented: Binding(
            get: { introStats != nil },
            set: { if !$0 { introStats = nil } }
        )) {
            if let stats = introStats {
                TravelShareIntroSheet(photoCount: stats.count, megabytes: stats.megabytes, onStart: {
                    TravelShareIntro.hasShown = true
                    introStats = nil
                    Task { await TravelShareEngine.shared.setEnabled(true) }
                }, onLater: {
                    TravelShareIntro.hasShown = true
                    introStats = nil
                    travelShareEnabled = false
                    Task { await TravelShareEngine.shared.setEnabled(false) }
                })
            }
        }
        .task { await reloadParticipants() }
        .onAppear { counter.update(phase: current.phase, pendingUpload: current.pendingUpload, pendingDownload: current.pendingDownload) }
        .onChange(of: current) { _, new in
            counter.update(phase: new.phase, pendingUpload: new.pendingUpload, pendingDownload: new.pendingDownload)
            if case .syncing = new.phase { isSyncing = true } else { isSyncing = false }
        }
    }

    // MARK: 狀態卡

    private func statusSection(status: TravelShareStatus, phase: TravelSharePhase) -> some View {
        let current = snapshot
        return Section {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    DoodlePill(
                        label: isFeatureOn ? TravelShareUIText.roleText(status.role) : String(localized: "同步已停用"),
                        icon: roleIcon(status.role),
                        fill: roleFill(status.role)
                    )
                    .fixedSize()
                    Spacer(minLength: 0)
                    if case .syncing = phase {
                        ProgressView().controlSize(.small).tint(theme.inkSoft)
                            .accessibilityLabel(Text("同步中"))
                    }
                }
                DoodleDashedLine()
                statusLine(label: String(localized: "狀態"), value: statusText(current))
                statusLine(label: String(localized: "參與者"), value: TravelShareUIText.participantCountValueText(status.participantCount))
                statusLine(label: String(localized: "最後同步"), value: TravelShareUIText.lastSyncValueText(status.lastSyncAt))
                if status.pendingUploadCount + status.pendingDownloadCount > 0 {
                    statusLine(
                        label: String(localized: "待處理"),
                        value: String(localized: "待上傳 \(status.pendingUploadCount)・待下載 \(status.pendingDownloadCount)")
                    )
                }
            }
            .travelShareCardRow(background: theme.paper)
        } header: {
            DoodleSectionHeader(text: String(localized: "共享狀態"))
        }
    }

    private func statusLine(label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
                .parentFont(.doodleBody(13))
                .parentInkSoft()
            Spacer(minLength: 12)
            Text(value)
                .parentFont(.doodleHandwrite(15))
                .parentInk()
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
        }
        // VoiceOver 把「狀態」「第 1／7 張」唸成一個元素。
        .accessibilityElement(children: .combine)
    }

    private func roleIcon(_ role: TravelShareRole) -> String {
        switch role {
        case .none: return "person.2"
        case .owner: return "crown.fill"
        case .participant: return "person.2.fill"
        }
    }

    private func roleFill(_ role: TravelShareRole) -> Color {
        switch role {
        case .none: return theme.creamDeep
        case .owner: return theme.gold
        case .participant: return theme.green.opacity(0.6)
        }
    }

    // MARK: 參與者

    private func participantsSection(status: TravelShareStatus) -> some View {
        Section {
            if participants.isEmpty {
                HStack(spacing: 12) {
                    DoodleIconBadge(systemName: "person.crop.circle.badge.questionmark", tint: theme.ink, fill: theme.creamDeep)
                    Text(isLoadingParticipants ? String(localized: "讀取中…") : String(localized: "還沒有其他家長加入"))
                        .parentFont(.doodleBody(14))
                        .parentInkSoft()
                    Spacer(minLength: 0)
                }
                .travelShareCardRow(background: theme.paper)
            } else {
                ForEach(participants) { participant in
                    participantRow(participant, iAmOwner: status.role == .owner)
                        .travelShareCardRow(background: theme.paper)
                }
            }
        } header: {
            DoodleSectionHeader(text: String(localized: "參與者"))
        }
    }

    private func participantRow(_ participant: TravelShareParticipant, iAmOwner: Bool) -> some View {
        DoodleSettingsRow(
            icon: participant.isOwner ? "crown.fill" : "person.fill",
            iconFill: participant.isOwner ? theme.gold : theme.green.opacity(0.6),
            title: TravelShareUIText.participantName(participant),
            // 分隔符走既有的 "%@・%@" key（en 譯成 " · "），不要硬串「・」——
            // 同畫面的「待上傳 N・待下載 M」在 en 就是 " · "。
            subtitle: String(localized: "\(TravelShareUIText.acceptanceText(participant.acceptanceStatus))・\(TravelShareUIText.permissionText(participant.permission))")
        ) {
            HStack(spacing: 6) {
                if participant.isOwner {
                    DoodlePill(label: String(localized: "建立者"), fill: theme.gold, font: .doodleHandwrite(12))
                }
                if participant.isMe {
                    DoodlePill(label: String(localized: "我"), fill: theme.creamDeep, font: .doodleHandwrite(12))
                }
                if iAmOwner, !participant.isMe {
                    Button {
                        participantToRemove = participant
                    } label: {
                        if parentStyle != .classic && !visualStyle.isLegacyLook {
                            StyleChipFace("移除", kind: .negative)
                                // 視覺膠囊不變；命中區撐到 HIG 44pt。
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        } else {
                            Text("移除")
                                .parentFont(.doodleHandwrite(13))
                                .foregroundStyle(parentStyle == .classic ? Color.appDanger : theme.ink)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(Capsule().fill(parentStyle == .classic ? Color.clear : theme.red))
                                .overlay(Capsule().stroke(theme.ink, lineWidth: parentStyle == .classic ? 0 : 2))
                                // 視覺膠囊留在 Text；命中區撐到 HIG 44pt。
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("移除這位參與者"))
                }
            }
        }
    }

    // MARK: 動作

    private func actionsSection(phase: TravelSharePhase) -> some View {
        Section {
            Button {
                resync()
            } label: {
                DoodleSettingsRow(
                    icon: "arrow.triangle.2.circlepath.icloud",
                    iconFill: theme.blue.opacity(0.55),
                    title: isSyncing ? String(localized: "同步中…") : String(localized: "重新同步")
                ) {
                    if isSyncing {
                        ProgressView().controlSize(.small).tint(theme.inkSoft)
                    } else {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.bold))
                            .parentInkSoft(0.7)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isSyncing || !isFeatureOn)
            .travelShareCardRow(background: theme.paper)
        } footer: {
            // WP3（稽核 travel A10）：只推屬於目前家庭的旅行——加入別的家庭後，原本家庭的旅行
            // 留在這台、不會上傳（以前會以新增方式推進新家庭，包含另一位家長拍的照片）。
            DoodleSectionFooter(text: String(localized: "照片存在建立共享那位家長的 iCloud 空間。加入別的家庭後，原本家庭的旅行回憶只留在這台裝置，不會上傳到新家庭。我們不會存取你的旅行資料。"))
        }
    }

    private func errorSection(_ error: TravelShareError) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(parentStyle == .classic ? Color.appDanger : theme.ink)
                    Text(error.localizedTitle)
                        .parentFont(.doodleHandwrite(16))
                        .parentInk()
                }
                Text(error.localizedHint)
                    .parentFont(.doodleBody(13))
                    .parentInk()
                    .fixedSize(horizontal: false, vertical: true)
            }
            .travelShareCardRow(background: theme.red)
        } header: {
            DoodleSectionHeader(text: String(localized: "同步問題"))
        }
    }

    // MARK: 引擎呼叫

    private func reloadParticipants() async {
        isLoadingParticipants = true
        participants = await TravelShareEngine.shared.participants()
        isLoadingParticipants = false
    }

    /// 說明卡還沒確認 → 先呈現說明卡（「開始共享」才啟動引擎）；確認過 → 手動跑一輪。
    private func resync() {
        guard !isSyncing else { return }
        if !introShown {
            let container = modelContext.container
            Task {
                let stats = await TravelShareIntro.localPhotoStats(container: container)
                introStats = (count: stats.count, megabytes: TravelShareUIText.megabytes(fromBytes: stats.bytes))
            }
            return
        }
        isSyncing = true
        Task {
            await TravelShareEngine.shared.syncNow(reason: .manual)
            await reloadParticipants()
            if case .syncing = TravelShareStatus.shared.phase {
                // 引擎還在跑：onChange 會在離開 syncing 時放開按鈕。
            } else {
                isSyncing = false
            }
        }
    }

    private func remove(_ participant: TravelShareParticipant) {
        participantToRemove = nil
        Task {
            do {
                try await TravelShareEngine.shared.removeParticipant(id: participant.id)
                await reloadParticipants()
            } catch let error as TravelShareError {
                removeError = "\(error.localizedTitle)\n\(error.localizedHint)"
            } catch {
                removeError = error.localizedDescription
            }
        }
    }
}

// MARK: - Card-row treatment（同 SettingsView.settingsCardRow，該 modifier 是 fileprivate）

private extension View {
    func travelShareCardRow(background: Color, cornerRadius: CGFloat = 16) -> some View {
        modifier(TravelShareCardRowModifier(background: background, cornerRadius: cornerRadius))
    }
}

private struct TravelShareCardRowModifier: ViewModifier {
    var background: Color
    var cornerRadius: CGFloat

    @Environment(\.parentUIStyle) private var parentStyle

    func body(content: Content) -> some View {
        if parentStyle == .classic {
            content
        } else {
            content
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .doodleCardStyle(background: background, cornerRadius: cornerRadius)
                .doodleListRow(vertical: 3)
        }
    }
}
