import SwiftUI
import SwiftData

@Observable
final class AppState {
    var currentProfile: UserProfile?
    var isParentMode: Bool = false
    var showPINEntry: Bool = false
    /// Selected tab for ParentTabView. Hoisted here so in-app banners can
    /// switch tabs (e.g. Dashboard's pending banner → Approval tab).
    var selectedParentTab: Int = 0
    /// Selected tab for ChildTabView. Lets the Today star button jump to
    /// the reward shop without having to pass bindings through the view tree.
    var selectedChildTab: Int = 0
    /// 1.9 今日約定卡 → 「我的」頁約定記錄區的捲動訊號：點卡時設新
    /// token 再切 tab，MyProfileView 消費後清空（nil＝沒有待辦捲動）。
    var scrollToAgreementsToken: UUID?
    /// 1.17 PR7（規格 §6.2；設計 §1.3、R7）：§6「開始雙向同步之前」檢視的全螢幕，掛在
    /// `ParentTabView`（不擋小孩端）。自動跳出與設定頁入口共用這一個旗標——只有一個呈現者，
    /// 不會有兩個 cover 疊在一起。開關關閉時 `memberNeedsActivationReview` 永遠 false，
    /// 沒有任何一條路會把它設成 true。
    var showMemberActivationReview = false
    /// 這次開 App 之後家長關過一次檢視（完成、暫時不要、稍後再說）：不再**自動**跳出，
    /// 設定頁入口照樣進得去。只在記憶體：下次開 App 還需要檢視就再跳一次。
    var memberActivationReviewDismissedThisSession = false
    /// 雙向開啟 G1：總覽的「有裝置想同步修改」橫幅 → 切到「設定」分頁並推「家庭成員」。橫幅設 true、
    /// `SettingsView` 消費後清掉（設定頁可能已經建好，也可能等切過去才建，兩種都接得到）。
    /// 開關關閉時橫幅不會出現，沒有任何一條路會把它設成 true。
    var pendingFamilyMembersPush = false

    var isLoggedIn: Bool {
        currentProfile != nil
    }

    // 1.17：換人時同步把 ThemeManager 綁到新的人（同一個 transaction），
    // 第一幀就是這個人的風格——經典簡約家長進家長區不會先閃一幀糖果貼紙。
    // DoodleThemeHost 的 .task 仍保留當冷啟動／遠端重建的備援。

    @MainActor
    func switchToChild(_ child: UserProfile) {
        ThemeManager.shared.bind(ownerID: child.id.uuidString, role: child.role)
        currentProfile = child
        isParentMode = false
        selectedChildTab = 0
    }

    @MainActor
    func switchToParent(_ parent: UserProfile) {
        ThemeManager.shared.bind(ownerID: parent.id.uuidString, role: parent.role)
        currentProfile = parent
        isParentMode = true
        selectedParentTab = 0
    }

    @MainActor
    func logout() {
        ThemeManager.shared.bind(ownerID: nil, role: nil)
        currentProfile = nil
        isParentMode = false
        selectedParentTab = 0
        selectedChildTab = 0
        scrollToAgreementsToken = nil
        // 家長區整棵收起來了，§6 檢視的 cover 也跟著收（下次進家長區再依條件自動跳出）。
        showMemberActivationReview = false
        pendingFamilyMembersPush = false
    }
}
