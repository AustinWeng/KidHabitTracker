import SwiftUI
import SwiftData

struct ParentTabView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var modelContext
    /// Palette switches re-emit this env key (DoodleThemeHost), which both
    /// re-evaluates body — so `.tint(Color.doodleInk)` re-resolves — and
    /// feeds `.onChange` below to restyle the UIKit tab bar.
    @Environment(\.doodlePalette) private var doodlePalette
    /// 1.17 畫面風格（每個家長各自存在 `visualStyle.<ownerID>`，DoodleThemeHost
    /// 注入）。經典簡約時在這裡把 1.8 的 `\.parentUIStyle` 注入成 `.classic`，
    /// 所以只有家長分頁與它們的 sheet 會看到 `.classic`；糖果貼紙／清爽繪本注入
    /// `.doodle`，實際畫法由 `\.visualStyle` 決定。Child mode / ProfilePicker /
    /// celebrations keep the environment default (.doodle) untouched.
    @Environment(\.visualStyle) private var visualStyle
    @Query private var families: [Family]
    /// 1.17（設計稿 B-parent／C-parent）：分頁列「審核」上的未讀數字徽章。
    /// 口徑和總覽的待審核橫幅一致（另一台裝置刪除、等這台決定的小孩不算）。
    @Query private var allTaskInstances: [TaskInstance]
    /// 1.17 PR7（§6.2）：§6 檢視畫面要拿整份 profiles（備份與 canonicalWins 對齊用）。
    @Query private var allProfiles: [UserProfile]
    @AppStorage(PendingChildDeletions.key) private var pendingChildDeletionsRaw = ""
    @AppStorage("familyCode") private var familyCode: String = ""
    /// B5: backstop for the post-join forced PIN setup (see
    /// `checkForcedPINSetupAfterJoin`).
    @State private var showForcedPINSetup = false

    private var syncService: CloudKitSyncService { .shared }

    private var parentUIStyle: ParentUIStyle {
        visualStyle.parentUIStyle
    }

    /// 徽章數字。手繪塗鴉與經典簡約回 0（`.badge(0)` 不畫徽章）——這兩條路要和 1.16
    /// 逐像素一致（§5.2），1.16 的分頁列沒有徽章。
    private var pendingApprovalBadge: Int {
        guard !visualStyle.isLegacyLook else { return 0 }
        let hidden = PendingChildDeletions.parse(pendingChildDeletionsRaw)
        return allTaskInstances.filter { instance in
            instance.status == .submitted
                && !(instance.owningChild.map { hidden.contains($0.id) } ?? false)
        }.count
    }

    var body: some View {
        @Bindable var appState = appState
        TabView(selection: $appState.selectedParentTab) {
            DashboardView()
                .modifier(TabletSystemTabBarVisibility())
                .onAppear {
                    #if DEBUG
                    let args = ProcessInfo.processInfo.arguments
                    if let tab = args.first(where: { $0.hasPrefix("-screenshotTab=") }) {
                        let value = String(tab.dropFirst("-screenshotTab=".count))
                        if let intValue = Int(value) {
                            appState.selectedParentTab = intValue
                        }
                    }
                    #endif
                }
                .tabItem {
                    Label("總覽", systemImage: "chart.bar.fill")
                }
                .tag(0)

            ApprovalQueueView()
                .modifier(TabletSystemTabBarVisibility())
                .tabItem {
                    Label("審核", systemImage: "checkmark.circle.fill")
                }
                .badge(pendingApprovalBadge)
                .tag(1)

            TaskManagementView()
                .modifier(TabletSystemTabBarVisibility())
                .tabItem {
                    Label("任務", systemImage: "list.bullet.clipboard.fill")
                }
                .tag(2)

            RewardManagementView()
                .modifier(TabletSystemTabBarVisibility())
                .tabItem {
                    Label("獎勵", systemImage: "gift.fill")
                }
                .tag(3)

            SettingsView()
                .modifier(TabletSystemTabBarVisibility())
                .tabItem {
                    Label("設定", systemImage: "gearshape.fill")
                }
                .tag(4)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if UIDevice.current.userInterfaceIdiom == .pad {
                TabletTabBar(
                    selection: $appState.selectedParentTab,
                    area: .parent,
                    approvalBadge: pendingApprovalBadge
                )
            }
        }
        .tint(parentUIStyle == .classic ? Color.appPrimary : Color.doodleInk)
        .environment(\.parentUIStyle, parentUIStyle)
        .onAppear {
            // 截圖掛鉤 -screenshotParentStyle=／-screenshotVisualStyle= 在
            // ThemeManager.load 處理（1.17 起風格是每人設定，不再寫全域 AppStorage）。
            ParentTabBarStyler.apply(parentUIStyle)
            requestNotificationPermissionOnce()
            checkForcedPINSetupAfterJoin()
        }
        .onChange(of: doodlePalette) { ParentTabBarStyler.apply(parentUIStyle) }
        // Style switches restyle the live UIKit tab bar in place (same
        // pattern as palette switches above).
        .onChange(of: visualStyle) { ParentTabBarStyler.apply(parentUIStyle) }
        .sheet(isPresented: $showForcedPINSetup) {
            if let family = families.first {
                ChangePINView(family: family, isForcedSetup: true) {
                    UserDefaults.standard.removeObject(forKey: "needsPINSetupAfterJoin")
                }
            }
        }
        // 1.17 PR7 驗收必修 5（規格 §6.2；設計 §1.3、R7）：成員這台有「單向期間的舊修改」要檢視時，
        // 家長一進家長區就自動跳出 §6 檢視（全螢幕）。**掛在這裡、不掛 App 分支樹**：§6 是家長的事，
        // 不能擋小孩端。只在出現／旗標翻成 true 的那一刻觸發；家長關過一次（完成、暫時不要、稍後再說）
        // 這次開 App 就不再自動跳，設定頁的入口照樣進得去（`appState.showMemberActivationReview`
        // 是兩者共用的唯一呈現者）。開關關閉時 `memberNeedsActivationReview` 永遠 false（只有成員
        // 路線會設，回到 1.16 路線時 `clearTwoWayRouteStatus` 收掉），這個 cover 一次都不會出現。
        .fullScreenCover(isPresented: $appState.showMemberActivationReview,
                         onDismiss: finishMemberActivationReview) {
            if let family = families.first {
                MemberActivationView(family: family, profiles: allProfiles,
                                     coordinator: syncService.makeActivationCoordinator(code: familyCode),
                                     onFinished: { appState.showMemberActivationReview = false })
            }
        }
        .onAppear { presentMemberActivationReviewIfNeeded() }
        .onChange(of: syncService.memberNeedsActivationReview) { _, needsReview in
            if needsReview { presentMemberActivationReviewIfNeeded() }
        }
    }

    /// §6 檢視的自動跳出條件（R7）：需要檢視、這次開 App 還沒被家長關過、沒有被移出家庭、
    /// 家長區自己的強制設定 PIN 沒有開著（同一個 view 一次只能呈現一個）、還沒在顯示。
    private func presentMemberActivationReviewIfNeeded() {
        #if DEBUG
        // 截圖驗證（simctl 截得到、點不到）：-screenshotMemberActivationCover 撥服務旗標的假狀態，
        // 走和正式一模一樣的自動跳出路徑（畫面內容由 MemberActivationView 的同一個掛鉤餵假報告）。
        if ProcessInfo.processInfo.arguments.contains("-screenshotMemberActivationCover"),
           !syncService.memberNeedsActivationReview {
            syncService.memberNeedsActivationReview = true
            return   // 上面這一行會觸發 onChange，由那裡接著呈現。
        }
        #endif
        guard syncService.memberNeedsActivationReview,
              !syncService.memberRemovedFromFamily,
              !appState.memberActivationReviewDismissedThisSession,
              !appState.showMemberActivationReview,
              !showForcedPINSetup,
              families.first != nil,
              !familyCode.isEmpty else { return }
        appState.showMemberActivationReview = true
    }

    /// cover 收起（完成、暫時不要、稍後再說、或設定頁入口進來後關掉）：這次開 App 不再自動跳，
    /// 並立刻同步一輪——完成啟用的話，下一輪成員同步才會把內容寫進成員記錄、收掉檢視旗標。
    private func finishMemberActivationReview() {
        appState.memberActivationReviewDismissedThisSession = true
        guard let family = families.first else { return }
        syncService.sync(family: family, profiles: allProfiles, context: modelContext)
    }

    /// B5: both join paths (onboarding AND Settings) persist
    /// `needsPINSetupAfterJoin` while the family still runs the default
    /// "0000" PIN. ProfilePickerView re-presents the forced sheet on cold
    /// start; this is the parent-area backstop for the Settings join path —
    /// kill the app around the join sheet and the next arrival here
    /// re-presents it. Semantics match ProfilePickerView exactly:
    /// default PIN → present; PIN already changed elsewhere → stale flag,
    /// clear it.
    private func checkForcedPINSetupAfterJoin() {
        guard UserDefaults.standard.bool(forKey: "needsPINSetupAfterJoin"),
              let family = families.first else { return }
        if family.isUsingDefaultPIN {
            showForcedPINSetup = true
        } else {
            UserDefaults.standard.removeObject(forKey: "needsPINSetupAfterJoin")
        }
    }

    /// S2.1.5: ask for notification permission the first time a parent
    /// reaches the parent area — in context, instead of ambushing every
    /// user (including kids) at cold start. One-shot via UserDefaults;
    /// the Settings toggle keeps its own contextual request. Skipped in
    /// screenshot mode so the system dialog never blocks marketing shots.
    private func requestNotificationPermissionOnce() {
        let flagKey = "didRequestNotificationPermission"
        guard !UserDefaults.standard.bool(forKey: flagKey),
              !ProcessInfo.processInfo.arguments.contains("-screenshotMode") else { return }
        UserDefaults.standard.set(true, forKey: flagKey)
        NotificationService.requestPermission()
    }
}
