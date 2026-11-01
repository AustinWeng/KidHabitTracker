import Foundation

// MARK: - 1.17.4 審查補修（P1-1／P2-2）：解析「目前的那一列」——API 骨架（紅燈 commit；下一個 commit 換成實作）

extension Sequence where Element == UserProfile {
    func liveRow(id: UUID) -> UserProfile? { first { $0.id == id } }
    var liveChildren: [UserProfile] { filter { $0.role == .child } }
}

/// P2-6：目前身分那一列已經不在 store。
enum CurrentProfileGuard {
    static func isStale(_ current: UserProfile?, in all: [UserProfile]) -> Bool { false }
}
