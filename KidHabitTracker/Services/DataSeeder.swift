import Foundation
import SwiftData

struct DataSeeder {

    private static let childAvatars = [
        "figure.child", "figure.child.circle", "figure.and.child.holdinghands",
        "face.smiling.inverse", "star.circle.fill"
    ]

    /// Seed initial data with user-provided child names.
    static func seedInitialData(in context: ModelContext, childNames: [String]) {
        let family = Family(name: "我的家庭", parentPIN: "0000")
        context.insert(family)

        let parent = UserProfile(
            family: family,
            name: "爸爸",
            role: .parent,
            avatarName: "person.fill"
        )
        context.insert(parent)

        // Create child profiles from user input
        var children: [UserProfile] = []
        for (index, name) in childNames.enumerated() {
            let avatar = childAvatars[index % childAvatars.count]
            let child = UserProfile(
                family: family,
                name: name,
                role: .child,
                avatarName: avatar
            )
            context.insert(child)
            let streak = StreakRecord(child: child)
            context.insert(streak)
            children.append(child)
        }

        seedTaskTemplates(family: family, in: context)
        seedDefaultRewards(family: family, in: context)

        // Assign default tasks to each child
        let templates = family.taskTemplates
        let defaultTasks = ["刷牙", "整理房間"]
        for child in children {
            for title in defaultTasks {
                if let template = templates.first(where: { $0.title == title }) {
                    let assignment = TaskAssignment(
                        template: template,
                        assignedTo: child,
                        recurrenceRule: .daily
                    )
                    context.insert(assignment)
                }
            }
        }

        try? context.save()
        TaskSchedulerService.generateTodaysTasks(in: context, for: family)
    }

    private static func seedTaskTemplates(family: Family, in context: ModelContext) {
        let templates: [(String, String, TaskCategory, Difficulty)] = [
            // 課業
            ("寫作業", "pencil.and.list.clipboard", .academics, .medium),
            ("閱讀 30 分鐘", "book.fill", .academics, .medium),
            ("練習注音", "character.textbox", .academics, .easy),
            ("練習英文", "a.circle.fill", .academics, .medium),
            // 家事
            ("洗碗", "sink.fill", .chores, .medium),
            ("倒垃圾", "trash.fill", .chores, .easy),
            ("擦桌子", "tablecells", .chores, .easy),
            ("整理房間", "bed.double.fill", .chores, .medium),
            ("摺衣服", "tshirt.fill", .chores, .easy),
            ("掃地拖地", "humidifier.fill", .chores, .hard),
            // 衛生
            ("刷牙", "mouth.fill", .hygiene, .easy),
            ("洗澡", "shower.fill", .hygiene, .easy),
            ("整理書包", "backpack.fill", .hygiene, .easy),
            // 運動
            ("戶外運動 30 分鐘", "figure.run", .exercise, .medium),
            ("跳繩", "figure.jumprope", .exercise, .medium),
            // 品格
            ("幫助弟弟妹妹", "heart.fill", .character, .easy),
            ("主動打招呼", "hand.wave.fill", .character, .easy),
        ]

        for (title, icon, category, difficulty) in templates {
            let template = TaskTemplate(
                family: family,
                title: title,
                iconName: icon,
                category: category,
                difficulty: difficulty
            )
            context.insert(template)
        }
    }

    private static func seedDefaultRewards(family: Family, in context: ModelContext) {
        let rewards: [(String, String, Int, RewardTier)] = [
            ("多看 15 分鐘電視", "tv.fill", 10, .small),
            ("選晚餐菜色", "fork.knife", 15, .small),
            ("晚睡 15 分鐘", "moon.stars.fill", 15, .small),
            ("買一本新書", "book.closed.fill", 30, .medium),
            ("選週末活動", "figure.hiking", 40, .medium),
            ("小玩具", "teddybear.fill", 50, .medium),
            ("遊樂園一日遊", "ferriswheel.fill", 100, .large),
            ("新遊戲", "gamecontroller.fill", 120, .large),
            ("許願清單大獎", "star.fill", 250, .epic),
        ]

        for (title, icon, cost, tier) in rewards {
            let reward = Reward(
                family: family,
                title: title,
                iconName: icon,
                cost: cost,
                tier: tier
            )
            context.insert(reward)
        }
    }

    private static func dateFrom(_ string: String) -> Date {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: string) ?? Date()
    }
}
