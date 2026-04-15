import Foundation
import SwiftData

@Model
final class Achievement {
    var id: UUID = UUID()
    var child: UserProfile?
    var badgeId: String = ""
    var earnedAt: Date = Date()

    init(child: UserProfile, badgeId: String) {
        self.id = UUID()
        self.child = child
        self.badgeId = badgeId
        self.earnedAt = Date()
    }
}

// Badge definitions (static catalog)
struct BadgeDefinition {
    let id: String
    let name: String
    let description: String
    let iconName: String

    static let all: [BadgeDefinition] = [
        BadgeDefinition(id: "early_bird", name: "早起鳥", description: "連續 5 天在早上 8 點前完成任務", iconName: "bird.fill"),
        BadgeDefinition(id: "busy_bee", name: "勤勞蜜蜂", description: "累計完成 50 個任務", iconName: "ant.fill"),
        BadgeDefinition(id: "habit_master", name: "好習慣大師", description: "連續 7 天完成所有任務", iconName: "star.circle.fill"),
        BadgeDefinition(id: "clean_star", name: "愛乾淨", description: "連續 14 天完成衛生類任務", iconName: "sparkles"),
        BadgeDefinition(id: "bookworm", name: "小書蟲", description: "累計完成 20 次閱讀任務", iconName: "book.fill"),
        BadgeDefinition(id: "helper", name: "助人為樂", description: "累計完成 10 個品格類任務", iconName: "heart.fill"),
        BadgeDefinition(id: "streak_3", name: "三連勝", description: "連續 3 天完成所有任務", iconName: "flame.fill"),
        BadgeDefinition(id: "streak_14", name: "兩週達人", description: "連續 14 天完成所有任務", iconName: "flame.circle.fill"),
        BadgeDefinition(id: "first_reward", name: "第一次兌換", description: "第一次成功兌換獎勵", iconName: "gift.fill"),
        BadgeDefinition(id: "all_categories", name: "全能王", description: "所有類別各完成至少 5 個任務", iconName: "crown.fill"),
    ]

    static func find(by id: String) -> BadgeDefinition? {
        all.first { $0.id == id }
    }
}
