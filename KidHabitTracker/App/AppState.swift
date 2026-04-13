import SwiftUI
import SwiftData

@Observable
final class AppState {
    var currentProfile: UserProfile?
    var isParentMode: Bool = false
    var showPINEntry: Bool = false

    var isLoggedIn: Bool {
        currentProfile != nil
    }

    func switchToChild(_ child: UserProfile) {
        currentProfile = child
        isParentMode = false
    }

    func switchToParent(_ parent: UserProfile) {
        currentProfile = parent
        isParentMode = true
    }

    func logout() {
        currentProfile = nil
        isParentMode = false
    }
}
