import SwiftUI
import SwiftData

/// 1.17 §3.5「你已被移出這個家庭」——成員路線讀到自己 status=removed 時擋住畫面的全螢幕頁
/// （SYNC_PR7_DESIGN.md §1.3）。記錄清理（retire）成員路線步驟 ④ 已做；這一頁純顯示＋兩個出口，
/// 兩個都要家長 PIN（規格 §3.5：「保留離線副本或清除，都要 PIN；不自動清除」）：
///
///   ① 保留離線副本，繼續使用：記 `RemovedNoticeAcknowledged.<code>`，這一頁不再擋
///      （設定頁留一列「已被移出（保留離線副本）」可重新進入）。同步已由服務層自然停止
///      （status=removed 每輪早退），資料一個位元都不動。
///   ② 清除這台裝置的資料：和設定頁「離開家庭並清除這台裝置」同一條路——被移出時 outbox
///      的事件已送不出去，仍列數字讓家長知道，確認後 retire（冪等）＋重新開啟時刪檔。
///
/// 顯示條件在 `KidHabitTrackerApp`：`memberRemovedFromFamily && !RemovedNoticeAcknowledged`。
/// **開關關閉時看不到這一頁**：`memberRemovedFromFamily` 只有成員路線會設（回到 1.16 路線時收掉）。
///
/// 風格（PR7 驗收指示 5）：這一頁掛在 App 分支樹，不在 ParentTabView 裡，拿不到它注入的
/// `\.parentUIStyle`——所以自己依 `\.visualStyle`（目前這個人的風格；還沒選人時是預設的糖果貼紙）
/// 注入：經典簡約走原生（grouped 底色、系統字），糖果貼紙／清爽繪本走 `\.styleTokens`
/// （`DoodlePaperBackground`、`parentFont`、`doodleCardStyle` 各自依風格分支）。
struct RemovedFromFamilyView: View {

    /// ① 之後回到原本的畫面（App 分支樹用 @State 立刻收起；設定頁的重新進入用它關 cover）。
    var onKeep: () -> Void = {}

    @Environment(AppState.self) private var appState
    @Environment(\.doodleTheme) private var theme
    @Environment(\.visualStyle) private var visualStyle
    @Query private var families: [Family]
    @AppStorage("familyCode") private var familyCode: String = ""

    private var syncService: CloudKitSyncService { .shared }

    private enum Action: String, Identifiable {
        case keep
        case clear

        var id: String { rawValue }

        var pinPrompt: String {
            switch self {
            case .keep:
                return String(localized: "這個動作需要家長同意，請輸入家長 PIN。")
            case .clear:
                return String(localized: "清除這台裝置的資料前，請再次輸入家長 PIN。")
            }
        }
    }

    @State private var pinAction: Action?
    /// 被移出後 outbox 裡送不出去的星星變動筆數（nil＝還沒問）。
    @State private var unsentStarEvents: Int?
    @State private var showUnsentWarning = false
    @State private var confirmClear = false
    @State private var isWorking = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    Spacer()
                    DoodleIconBadge(
                        systemName: "person.crop.circle.badge.xmark",
                        tint: theme.ink,
                        fill: theme.orange.opacity(0.45),
                        size: 70
                    )
                    .accessibilityHidden(true)
                    Spacer()
                }
                .padding(.top, 24)

                Text("你已被移出這個家庭")
                    .parentFont(.doodleDisplay(24))
                    .parentInk()
                    .frame(maxWidth: .infinity)
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)

                Text("建立家庭的家長不再接收這台的修改。這台上的資料還在，你可以保留離線副本，或清除這台裝置上的資料。")
                    .parentFont(.doodleHandwrite(16))
                    .parentInk()
                    .fixedSize(horizontal: false, vertical: true)

                keepCard
                clearCard
            }
            .parentInk()
            .padding(.horizontal, 24)
            .padding(.bottom, 32)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .background { DoodlePaperBackground() }
        .parentTint()
        .sheet(item: $pinAction) { action in
            if let family = families.primary {
                ParentPINGateSheet(family: family, subtitle: action.pinPrompt, onVerified: {}) { _ in
                    // 憑證只證明 PIN 通過；這一頁的兩個動作不吃 proof 參數。
                    // 等 PIN sheet 收起來再開下一個 alert（同 FamilyDeletedView 的做法）。
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        perform(action)
                    }
                }
            }
        }
        .alert("還有星星變動沒有傳回", isPresented: $showUnsentWarning) {
            Button("取消", role: .cancel) {}
            Button("仍要清除", role: .destructive) { confirmClear = true }
        } message: {
            // 鐵則 3：被移出時事件已送不出去——不寫「先連上網路再試」。
            Text("這台還有 \(unsentStarEvents ?? 0) 筆星星變動沒能傳回家庭。你已被移出，這些變動送不出去了；清除後會一併刪除。")
        }
        .alert("清除這台裝置的資料？", isPresented: $confirmClear) {
            Button("取消", role: .cancel) {}
            Button("關閉同步並清除", role: .destructive) { clearThisDevice() }
        } message: {
            Text("這台會先關閉 iCloud 同步，再清除這台裝置上的資料（包含孩子的日記錄音、照片與旅行照片），完成後需要重新開啟 App。其他裝置不受影響。清除後無法復原，建議先匯出備份。")
        }
        // 放在最外層：背景、卡片、按鈕與 PIN sheet 都依同一個風格分支（見型別註解）。
        .environment(\.parentUIStyle, visualStyle.parentUIStyle)
    }

    // MARK: - Cards

    private var keepCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                if RemovedNoticeAcknowledged.isAcknowledged(code: familyCode) {
                    onKeep()   // 設定頁重新進入：已經記過，關閉不改資料、不重問 PIN。
                } else {
                    pinAction = .keep
                }
            } label: {
                Label("保留離線副本，繼續使用", systemImage: "tray.and.arrow.down")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.doodle(.primary, fullWidth: true))
            .disabled(isWorking)

            Text("資料留在這台，之後不再和這個家庭同步。")
                .parentFont(.doodleBody(13))
                .parentInkSoft()
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle(background: theme.paper)
        .doodleShadowOffsetPadding()
    }

    private var clearCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(role: .destructive) {
                pinAction = .clear
            } label: {
                Label("清除這台裝置的資料", systemImage: "iphone.slash")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.doodle(.danger, fullWidth: true))
            .disabled(isWorking)

            Text("只清除這台裝置，完成後需要重新開啟 App；其他裝置不受影響。")
                .parentFont(.doodleBody(13))
                .parentInkSoft()
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle(background: theme.paper)
        .doodleShadowOffsetPadding()
    }

    // MARK: - Actions

    private func perform(_ action: Action) {
        switch action {
        case .keep:
            RemovedNoticeAcknowledged.acknowledge(code: familyCode)
            onKeep()
        case .clear:
            guard !isWorking else { return }
            isWorking = true
            let code = familyCode
            Task { @MainActor in
                // 被移出＝事件送不出去；只盤點數字讓家長知道，不再嘗試送（§3.5）。
                let readiness = await syncService.makeDeparture(code: code).readiness()
                isWorking = false
                if readiness.needsConfirmation {
                    unsentStarEvents = readiness.unsentStarEvents
                    showUnsentWarning = true
                } else {
                    confirmClear = true
                }
            }
        }
    }

    /// ②：retire 冪等（記錄多半已被步驟 ④ 清掉；還在就補清）→ 重新開啟時刪檔，不經鏡射。
    private func clearThisDevice() {
        guard !isWorking else { return }
        isWorking = true
        let code = familyCode
        Task { @MainActor in
            _ = await syncService.makeDeparture(code: code).retire(reason: .removed)
            DeviceLocalWipe.armClearingLocalState()
            appState.logout()
        }
    }
}
