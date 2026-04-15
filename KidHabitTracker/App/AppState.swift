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

    var isLoggedIn: Bool {
        currentProfile != nil
    }

    func switchToChild(_ child: UserProfile) {
        currentProfile = child
        isParentMode = false
        selectedChildTab = 0
    }

    func switchToParent(_ parent: UserProfile) {
        currentProfile = parent
        isParentMode = true
        selectedParentTab = 0
    }

    func logout() {
        currentProfile = nil
        isParentMode = false
        selectedParentTab = 0
        selectedChildTab = 0
    }
}
