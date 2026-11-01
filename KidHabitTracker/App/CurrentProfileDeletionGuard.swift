import SwiftUI

/// 1.17.4 審查補修（P2-6）：目前身分那一列被刪掉（同一個 Apple ID 的另一台合併後刪空列、經鏡射進來；或另一台
/// 刪了小孩）時，`appState.currentProfile` 會指向已刪除的 model，讀它的屬性可能直接 trap。`allProfiles` 一變動就
/// 檢查，成立就登出回選人頁。包成 ViewModifier：`ContentView` 的修飾鏈已在型別檢查時限邊緣。
struct CurrentProfileDeletionGuard: ViewModifier {
    let allProfiles: [UserProfile]
    @Environment(AppState.self) private var appState

    func body(content: Content) -> some View {
        content.onChange(of: allProfiles.count) { _, _ in
            if CurrentProfileGuard.isStale(appState.currentProfile, in: allProfiles) {
                appState.logout()
            }
        }
    }
}
