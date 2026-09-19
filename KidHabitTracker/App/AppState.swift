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
    }
}
