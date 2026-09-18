import Foundation
import SwiftData
#if DEBUG
import AVFoundation
import UIKit
#endif

struct DataSeeder {

    /// Avoid compound symbols like `figure.and.child.holdinghands` — their
    /// internal sublayers (e.g. "child1") can log noisy
    /// "No symbol named … found in system symbol set" warnings on iOS 26.
    private static let childAvatars = [
        "figure.child", "face.smiling.inverse", "star.circle.fill",
        "heart.circle.fill", "moon.circle.fill"
    ]

    /// Ensure a family has the default level ladder. Idempotent — safe to
    /// call on existing installs that predate the LevelDefinition feature.
    /// 1.10: names are seeded through the String Catalog (localizedSeedTitle)
    /// so a new family gets tier names in its own language; identity across
    /// languages is the builtinKey, never the name.
    static func ensureLevelDefinitions(for family: Family, in context: ModelContext) {
        guard ((family.levelDefinitions ?? []).isEmpty) else { return }
        for entry in LevelDefinition.defaults {
            context.insert(LevelDefinition(
                family: family,
                order: entry.order,
                name: localizedSeedTitle(entry.name),
                requiredStars: entry.required,
                iconName: entry.icon,
                builtinKey: entry.key
            ))
        }
    }

    /// Runs a catalog constant through the String Catalog at seed time (the
    /// zh-Hant constant IS the key, so an untranslated key falls back to the
    /// original). ONLY for seeding new rows — `backfillBuiltinKeys` must keep
    /// matching on the raw 1.9-era constants and never localizes.
    private static func localizedSeedTitle(_ zhHantKey: String) -> String {
        String(localized: String.LocalizationValue(zhHantKey))
    }

    /// Built-in templates auto-assigned to every new child (first-run seed
    /// and Settings "新增小孩"). Keys into `defaultTemplates`.
    static let defaultChildTaskKeys = ["brush_teeth", "tidy_room"]

    /// Seed initial data with user-provided child names and optional parent name.
    static func seedInitialData(in context: ModelContext, childNames: [String], parentName: String = String(localized: "家長")) {
        let family = Family(name: String(localized: "我的家庭"), parentPIN: "0000")
        context.insert(family)
        ensureLevelDefinitions(for: family, in: context)

        let parent = UserProfile(
            family: family,
            name: parentName.isEmpty ? String(localized: "家長") : parentName,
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

        // Assign default tasks to each child (stable keys, not titles —
        // titles become locale-dependent in 1.10).
        let templates = family.taskTemplates ?? []
        for child in children {
            for key in defaultChildTaskKeys {
                if let template = templates.first(where: { $0.builtinKey == key }) {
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
        TaskSchedulerService.reconcileAssignments(in: context, for: family)
        TaskSchedulerService.generateTodaysTasks(in: context, for: family)
    }

    /// Built-in template catalog — single source of truth shared by first-run
    /// seeding, the Settings "restore defaults" action AND the 1.10 upgrade
    /// backfill. `key` is the stable builtinKey (identity across languages).
    /// `title` MUST stay the raw zh-Hant constant forever: it doubles as the
    /// String Catalog key (seed paths localize via localizedSeedTitle) AND as
    /// the exact-match needle backfillBuiltinKeys uses to claim pre-1.10 rows
    /// — localizing it here would break that claim pass.
    /// NEVER change a shipped key: it is the cross-device merge identity.
    static let defaultTemplates: [(key: String, title: String, icon: String, category: TaskCategory, difficulty: Difficulty)] = [
        // 課業
        ("do_homework", "寫作業", "list.bullet.clipboard.fill", .academics, .medium),
        ("read_30min", "閱讀 30 分鐘", "book.fill", .academics, .medium),
        ("practice_zhuyin", "練習注音", "character.textbox", .academics, .easy),
        ("practice_english", "練習英文", "a.circle.fill", .academics, .medium),
        // 家事
        ("wash_dishes", "洗碗", "sink.fill", .chores, .medium),
        ("take_out_trash", "倒垃圾", "trash.fill", .chores, .easy),
        ("wipe_table", "擦桌子", "tablecells", .chores, .easy),
        ("tidy_room", "整理房間", "bed.double.fill", .chores, .medium),
        ("fold_clothes", "摺衣服", "tshirt.fill", .chores, .easy),
        ("sweep_mop", "掃地拖地", "sparkles", .chores, .hard),
        // 衛生
        ("brush_teeth", "刷牙", "mouth.fill", .hygiene, .easy),
        ("take_shower", "洗澡", "shower.fill", .hygiene, .easy),
        ("pack_schoolbag", "整理書包", "backpack.fill", .hygiene, .easy),
        // 運動
        ("outdoor_30min", "戶外運動 30 分鐘", "figure.run", .exercise, .medium),
        ("jump_rope", "跳繩", "figure.jumprope", .exercise, .medium),
        // 品格
        ("help_siblings", "幫助弟弟妹妹", "heart.fill", .character, .easy),
        ("greet_actively", "主動打招呼", "hand.wave.fill", .character, .easy),
    ]

    /// Built-in reward catalog — see `defaultTemplates`.
    static let defaultRewards: [(key: String, title: String, icon: String, cost: Int, tier: RewardTier)] = [
        ("tv_15min", "多看 15 分鐘電視", "tv.fill", 10, .small),
        ("choose_dinner", "選晚餐菜色", "fork.knife", 15, .small),
        ("stay_up_15min", "晚睡 15 分鐘", "moon.stars.fill", 15, .small),
        ("new_book", "買一本新書", "book.closed.fill", 30, .medium),
        ("choose_weekend", "選週末活動", "figure.hiking", 40, .medium),
        ("small_toy", "小玩具", "teddybear.fill", 50, .medium),
        ("theme_park_day", "遊樂園一日遊", "ferriswheel", 100, .large),
        ("new_game", "新遊戲", "gamecontroller.fill", 120, .large),
        ("wish_grand_prize", "許願清單大獎", "star.fill", 250, .epic),
    ]

    private static func seedTaskTemplates(family: Family, in context: ModelContext) {
        for entry in defaultTemplates {
            let template = TaskTemplate(
                family: family,
                title: localizedSeedTitle(entry.title),
                iconName: entry.icon,
                category: entry.category,
                difficulty: entry.difficulty,
                builtinKey: entry.key
            )
            context.insert(template)
        }
    }

    private static func seedDefaultRewards(family: Family, in context: ModelContext) {
        for entry in defaultRewards {
            let reward = Reward(
                family: family,
                title: localizedSeedTitle(entry.title),
                iconName: entry.icon,
                cost: entry.cost,
                tier: entry.tier,
                builtinKey: entry.key
            )
            context.insert(reward)
        }
    }

    // MARK: - 1.10 upgrade backfill

    /// One-shot (but idempotent) claim pass for installs that predate
    /// builtinKey: any template/reward/level whose builtinKey is nil and
    /// whose title/name EXACTLY equals the original zh-Hant catalog constant
    /// is claimed as that built-in. Renamed or parent-created items stay nil.
    ///
    /// Deliberately does NOT touch updatedAt: this is local metadata
    /// completion, not a user edit — bumping the merge clock here would make
    /// every device's untouched copy "newer" and steal group arbitration
    /// from real edits on other devices. The key still propagates without a
    /// bump: snapshots always carry builtinKey once set, and merge adopts it
    /// via "non-nil wins" (not last-writer-wins), so it rides along with the
    /// next natural sync regardless of clocks.
    static func backfillBuiltinKeys(for family: Family, in context: ModelContext) {
        let templateKeyByTitle = Dictionary(
            uniqueKeysWithValues: defaultTemplates.map { ($0.title, $0.key) }
        )
        for template in (family.taskTemplates ?? []) where template.builtinKey == nil {
            if let key = templateKeyByTitle[template.title] {
                template.builtinKey = key
            }
        }

        let rewardKeyByTitle = Dictionary(
            uniqueKeysWithValues: defaultRewards.map { ($0.title, $0.key) }
        )
        for reward in (family.rewards ?? []) where reward.builtinKey == nil {
            if let key = rewardKeyByTitle[reward.title] {
                reward.builtinKey = key
            }
        }

        let levelKeyByName = Dictionary(
            uniqueKeysWithValues: LevelDefinition.defaults.map { ($0.name, $0.key) }
        )
        for level in (family.levelDefinitions ?? []) where level.builtinKey == nil {
            if let key = levelKeyByName[level.name] {
                level.builtinKey = key
            }
        }
    }

    /// Restores the built-in templates & rewards that the user has deleted
    /// (or that never existed on this install). Idempotent — running it when
    /// everything is present is a no-op. For each built-in item, by
    /// builtinKey (stable across renames AND languages — a renamed built-in
    /// still counts as present, so restore no longer duplicates it):
    /// - an active item already exists → skip
    /// - an inactive item exists → reactivate it (keeps its id; assignments
    ///   that were retired on deletion stay retired — parents re-assign)
    /// - nothing exists → create it, appended after the current max sortOrder
    /// Callers run after the launch backfill has claimed legacy rows, so a
    /// nil builtinKey here really means "not this built-in".
    /// Caller is responsible for save + sync().
    static func restoreDefaultTemplatesAndRewards(
        for family: Family,
        in context: ModelContext
    ) -> (templates: Int, rewards: Int) {
        var restoredTemplates = 0
        var restoredRewards = 0

        let existingTemplates = family.taskTemplates ?? []
        var nextTemplateOrder = (existingTemplates.map(\.sortOrder).max() ?? 0) + 1
        for entry in defaultTemplates {
            let matches = existingTemplates.filter { $0.builtinKey == entry.key }
            if matches.contains(where: { $0.isActive }) {
                continue  // already present and active
            }
            if let inactive = matches.first {
                inactive.isActive = true  // reactivate, keeping the original id
                // Fresh updatedAt so the revival beats any deletion tombstone
                // in the cross-device merge ("deleted then re-created").
                inactive.updatedAt = Date()
                restoredTemplates += 1
            } else {
                let template = TaskTemplate(
                    family: family,
                    title: localizedSeedTitle(entry.title),
                    iconName: entry.icon,
                    category: entry.category,
                    difficulty: entry.difficulty,
                    sortOrder: nextTemplateOrder,
                    builtinKey: entry.key
                )
                context.insert(template)
                nextTemplateOrder += 1
                restoredTemplates += 1
            }
        }

        let existingRewards = family.rewards ?? []
        var nextRewardOrder = (existingRewards.map(\.sortOrder).max() ?? 0) + 1
        for entry in defaultRewards {
            let matches = existingRewards.filter { $0.builtinKey == entry.key }
            if matches.contains(where: { $0.isActive }) {
                continue  // already present and active
            }
            if let inactive = matches.first {
                inactive.isActive = true  // reactivate, keeping id + history
                // Fresh updatedAt so the revival beats any deletion tombstone
                // in the cross-device merge ("deleted then re-created").
                inactive.updatedAt = Date()
                restoredRewards += 1
            } else {
                let reward = Reward(
                    family: family,
                    title: localizedSeedTitle(entry.title),
                    iconName: entry.icon,
                    cost: entry.cost,
                    tier: entry.tier,
                    sortOrder: nextRewardOrder,
                    builtinKey: entry.key
                )
                context.insert(reward)
                nextRewardOrder += 1
                restoredRewards += 1
            }
        }

        return (restoredTemplates, restoredRewards)
    }

    private static func dateFrom(_ string: String) -> Date {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: string) ?? Date()
    }

    #if DEBUG
    // Demo identities are matched by name in the -screenshotAgreement hooks
    // (KidHabitTrackerApp), so they live in shared constants. Localized so
    // en/ja marketing screenshots read natively.
    static var demoElderChildName: String { String(localized: "阿倢") }
    static var demoYoungerChildName: String { String(localized: "沛沛") }

    /// Seeds rich demo data for App Store screenshot generation. Only compiled in DEBUG.
    /// Trigger via launch argument "-screenshotMode" in App entry point.
    static func seedScreenshotDemoData(in context: ModelContext) {
        let family = Family(name: String(localized: "我的家庭"), parentPIN: "0000")
        context.insert(family)
        ensureLevelDefinitions(for: family, in: context)

        let parent = UserProfile(family: family, name: String(localized: "爸爸"), role: .parent, avatarName: "person.fill")
        context.insert(parent)

        // Two children with rich state (elder 8yo, younger 4.5yo)
        let jie = UserProfile(family: family, name: demoElderChildName, role: .child, avatarName: "face.smiling.inverse")
        jie.totalStarsEarned = 127
        jie.currentStars = 42
        jie.gender = Gender.female.rawValue
        jie.birthDate = Calendar.current.date(byAdding: .month, value: -(8 * 12 + 2), to: Date())
        context.insert(jie)

        let pei = UserProfile(family: family, name: demoYoungerChildName, role: .child, avatarName: "star.circle.fill")
        pei.totalStarsEarned = 58
        pei.currentStars = 18
        pei.gender = Gender.female.rawValue
        pei.birthDate = Calendar.current.date(byAdding: .month, value: -(4 * 12 + 6), to: Date())
        context.insert(pei)

        // Growth history for the S4 screenshots: ~9 measurements over the
        // last year each, tracking just above the WHO girls median (P50–P60)
        // so the chart shows a natural, believable curve.
        let jieGrowth: [(daysAgo: Int, ht: Double, wt: Double, note: String?)] = [
            (330, 122.1, 23.6, String(localized: "學校健康檢查")),
            (290, 122.8, 24.0, nil),
            (250, 123.6, 24.3, nil),
            (210, 124.3, 24.7, nil),
            (170, 125.0, 25.0, String(localized: "回診順便量的")),
            (130, 125.8, 25.4, nil),
            (90, 126.5, 25.8, nil),
            (50, 127.2, 26.1, nil),
            (10, 127.9, 26.5, String(localized: "在家量")),
        ]
        let peiGrowth: [(daysAgo: Int, ht: Double, wt: Double, note: String?)] = [
            (330, 99.8, 14.9, String(localized: "幼兒園量的")),
            (290, 100.6, 15.2, nil),
            (250, 101.4, 15.4, nil),
            (210, 102.1, 15.7, nil),
            (170, 102.9, 16.0, nil),
            (130, 103.6, 16.2, String(localized: "健兒門診")),
            (90, 104.3, 16.5, nil),
            (50, 105.0, 16.8, nil),
            (10, 105.7, 17.0, String(localized: "在家量")),
        ]
        for (child, rows) in [(jie, jieGrowth), (pei, peiGrowth)] {
            for row in rows {
                let date = Calendar.current.date(byAdding: .day, value: -row.daysAgo, to: Date()) ?? Date()
                let record = GrowthRecord(
                    child: child, date: date,
                    heightCm: row.ht, weightKg: row.wt, note: row.note
                )
                context.insert(record)
            }
        }

        let jieStreak = StreakRecord(child: jie)
        jieStreak.currentStreak = 7
        jieStreak.longestStreak = 12
        jieStreak.lastCompletedDate = Date()
        context.insert(jieStreak)

        let peiStreak = StreakRecord(child: pei)
        peiStreak.currentStreak = 3
        peiStreak.longestStreak = 5
        peiStreak.lastCompletedDate = Date()
        context.insert(peiStreak)

        seedTaskTemplates(family: family, in: context)
        seedDefaultRewards(family: family, in: context)

        let templates = family.taskTemplates ?? []
        let today = Calendar.current.startOfDay(for: Date())

        // Elder child's tasks: 2 approved (with stars), 1 submitted (awaiting review), 2 pending.
        // Looked up by builtinKey — template titles are seeded in the current
        // UI language, so a zh title match would come up empty on en/ja.
        let jieTasks: [(String, TaskStatus)] = [
            ("do_homework", .approved),
            ("read_30min", .approved),
            ("wash_dishes", .submitted),
            ("brush_teeth", .pending),
            ("tidy_room", .pending),
        ]
        for (key, status) in jieTasks {
            guard let template = templates.first(where: { $0.builtinKey == key }) else { continue }
            let assignment = TaskAssignment(template: template, assignedTo: jie, recurrenceRule: .daily)
            context.insert(assignment)
            let instance = TaskInstance(assignment: assignment, date: today)
            instance.status = status
            if status == .approved {
                instance.reviewedAt = Date()
                instance.pointsAwarded = template.pointValue
            } else if status == .submitted {
                instance.submittedAt = Date()
            }
            context.insert(instance)
        }

        // Younger child's tasks: 1 approved, 1 submitted, 1 pending
        let peiTasks: [(String, TaskStatus)] = [
            ("brush_teeth", .approved),
            ("tidy_room", .submitted),
            ("help_siblings", .pending),
        ]
        for (key, status) in peiTasks {
            guard let template = templates.first(where: { $0.builtinKey == key }) else { continue }
            let assignment = TaskAssignment(template: template, assignedTo: pei, recurrenceRule: .daily)
            context.insert(assignment)
            let instance = TaskInstance(assignment: assignment, date: today)
            instance.status = status
            if status == .approved {
                instance.reviewedAt = Date()
                instance.pointsAwarded = template.pointValue
            } else if status == .submitted {
                instance.submittedAt = Date()
            }
            context.insert(instance)
        }

        // 阿倢 achievements (for profile screen)
        for badgeId in ["early_bird", "bookworm", "streak_3"] {
            context.insert(Achievement(child: jie, badgeId: badgeId))
        }

        // Redemption demo rows so the parent-side screenshots exercise the
        // pending-redemption banner/queue and the dashboard history list:
        // one pending request (沛沛) + two resolved ones (阿倢).
        let rewardCatalog = (family.rewards ?? []).sorted { $0.cost < $1.cost }
        if let cheap = rewardCatalog.first {
            let pending = RewardRedemption(reward: cheap, redeemedBy: pei)
            pending.requestedAt = Calendar.current.date(byAdding: .hour, value: -2, to: Date()) ?? Date()
            context.insert(pending)
        }
        if rewardCatalog.count > 2 {
            let approved = RewardRedemption(reward: rewardCatalog[2], redeemedBy: jie)
            approved.status = .approved
            approved.requestedAt = Calendar.current.date(byAdding: .day, value: -1, to: Date()) ?? Date()
            approved.resolvedAt = approved.requestedAt.addingTimeInterval(3600)
            context.insert(approved)
        }
        if rewardCatalog.count > 3 {
            let denied = RewardRedemption(reward: rewardCatalog[3], redeemedBy: jie)
            denied.status = .denied
            denied.requestedAt = Calendar.current.date(byAdding: .day, value: -3, to: Date()) ?? Date()
            denied.resolvedAt = denied.requestedAt.addingTimeInterval(3600)
            context.insert(denied)
        }

        // 1.9 約定機制 demo rows（-screenshotAgreement 驗證／行銷截圖用）：
        // 阿倢 1 筆進行中（帶補救任務，今天頁出現 🤝 卡）＋ 1 筆已賺回。
        let makeup = TaskInstance(
            makeupFor: jie, title: String(localized: "幫忙擦桌子"), pointValue: 2, date: today
        )
        context.insert(makeup)
        let activePenalty = PenaltyRecord(
            child: jie, reason: String(localized: "沒收拾玩具"), stars: 2,
            makeupInstanceId: makeup.id, makeupTitle: makeup.makeupTitle
        )
        activePenalty.createdAt = Calendar.current.date(byAdding: .hour, value: -1, to: Date()) ?? Date()
        context.insert(activePenalty)

        let redeemedPenalty = PenaltyRecord(
            child: jie, reason: String(localized: "賴皮不睡覺"), stars: 1,
            makeupInstanceId: UUID(), makeupTitle: String(localized: "自己收玩具")
        )
        redeemedPenalty.redeemedStars = 1
        redeemedPenalty.statusEnum = .redeemed
        redeemedPenalty.createdAt = Calendar.current.date(byAdding: .day, value: -6, to: Date()) ?? Date()
        context.insert(redeemedPenalty)

        // 1.11 語音日記 demo（-screenshotDiary 驗證／行銷截圖用）：
        // 阿倢 2 篇 —— 溜滑梯畫恐龍（happy＋照片）＋游泳好累（sleepy）。
        // 音檔＝程式生成 1.2 秒的柔和嗶聲 m4a（不放大檔）；audioDuration
        // 欄位存設計卡的展示時長（0:41／0:18），驅動清單播放 pill 的顯示。
        let demoTone = makeDemoToneM4A()
        let diary1 = DiaryEntry(
            child: jie,
            text: String(localized: "今天在學校跟小美一起玩溜滑梯，後來下雨了我們就去教室畫畫，我畫了一隻大恐龍。"),
            mood: .happy,
            audioData: demoTone,
            audioDuration: 41
        )
        diary1.photos = [DiaryComposeView.demoGradientPhotoData()].compactMap { $0 }
        context.insert(diary1)

        let diary2 = DiaryEntry(
            child: jie,
            text: String(localized: "今天好累，游泳課游了好多趟，晚上想早點睡覺。"),
            mood: .sleepy,
            audioData: demoTone,
            audioDuration: 18
        )
        let diary2Date = Calendar.current.date(byAdding: .day, value: -2, to: Date()) ?? Date()
        diary2.date = diary2Date
        diary2.createdAt = diary2Date
        context.insert(diary2)

        // 1.15 旅行回憶 demo：四趟家庭旅行（阿倢＋沛沛都是參與者）。日期用絕對
        // 日期（不相對今天）、座標為真實地標、照片用依地點程式畫的插畫明信片
        //（DemoPostcard，無外部素材）、geocodeStatus done。
        seedDemoTrips(familyId: family.id, participants: [jie, pei], in: context)

        try? context.save()
    }

    /// 絕對日期（當地時區 00:00）—— demo 旅行不相對今天，截圖與測試才穩定。
    private static func demoDay(_ year: Int, _ month: Int, _ day: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: year, month: month, day: day)) ?? Date()
    }

    /// 1.15 旅行回憶 demo：四趟旅行（沖繩／東京／台東／回阿嬤家），每個地點
    /// 1～2 張 TravelPhoto。家庭層級的回憶，兩個小孩都列為參與者、不做比較。
    /// 1.16 PR1：旅行住獨立的 Travel store，掛家庭改用 familyId（值拷貝，非關係）。
    private static func seedDemoTrips(familyId: UUID, participants: [UserProfile], in context: ModelContext) {
        struct PlaceSpec {
            let name: String
            let latitude: Double
            let longitude: Double
            let countryCode: String
            let adminArea: String
            let locality: String
            let visited: Date
            let quote: String
            let firstTags: [String]
            let photoCount: Int
            /// 示範照片的插畫主題；同地點第 k 張用 variant k（換構圖／配色）。
            let postcard: DemoPostcard
        }
        struct TripSpec {
            let title: String
            let start: Date
            let end: Date
            let places: [PlaceSpec]
        }

        let trips: [TripSpec] = [
            TripSpec(
                title: String(localized: "沖繩親子遊"),
                start: demoDay(2025, 7, 20), end: demoDay(2025, 7, 24),
                places: [
                    PlaceSpec(name: String(localized: "美麗海水族館"), latitude: 26.694, longitude: 127.878,
                              countryCode: "JP", adminArea: String(localized: "沖繩縣"), locality: String(localized: "本部町"),
                              visited: demoDay(2025, 7, 21),
                              quote: String(localized: "阿倢說鯨鯊像一台公車！"),
                              firstTags: [String(localized: "第一次看鯨鯊")], photoCount: 2,
                              postcard: .aquarium),
                    PlaceSpec(name: String(localized: "萬座毛"), latitude: 26.505, longitude: 127.851,
                              countryCode: "JP", adminArea: String(localized: "沖繩縣"), locality: String(localized: "恩納村"),
                              visited: demoDay(2025, 7, 22), quote: "", firstTags: [], photoCount: 1,
                              postcard: .manzamo),
                    PlaceSpec(name: String(localized: "那霸國際通"), latitude: 26.215, longitude: 127.687,
                              countryCode: "JP", adminArea: String(localized: "沖繩縣"), locality: String(localized: "那霸市"),
                              visited: demoDay(2025, 7, 23), quote: "", firstTags: [], photoCount: 1,
                              postcard: .kokusaiStreet),
                ]
            ),
            TripSpec(
                title: String(localized: "東京春假"),
                start: demoDay(2026, 3, 28), end: demoDay(2026, 4, 2),
                places: [
                    PlaceSpec(name: String(localized: "淺草寺"), latitude: 35.7148, longitude: 139.7967,
                              countryCode: "JP", adminArea: String(localized: "東京都"), locality: String(localized: "台東區"),
                              visited: demoDay(2026, 3, 29), quote: "", firstTags: [], photoCount: 2,
                              postcard: .sensoji),
                    PlaceSpec(name: String(localized: "上野動物園"), latitude: 35.7166, longitude: 139.7714,
                              countryCode: "JP", adminArea: String(localized: "東京都"), locality: String(localized: "台東區"),
                              visited: demoDay(2026, 3, 30), quote: "", firstTags: [], photoCount: 1,
                              postcard: .uenoZoo),
                ]
            ),
            TripSpec(
                title: String(localized: "台東暑假"),
                start: demoDay(2026, 8, 8), end: demoDay(2026, 8, 10),
                places: [
                    PlaceSpec(name: String(localized: "三仙台"), latitude: 23.123, longitude: 121.410,
                              countryCode: "TW", adminArea: String(localized: "台東縣"), locality: String(localized: "成功鎮"),
                              visited: demoDay(2026, 8, 9), quote: "", firstTags: [], photoCount: 2,
                              postcard: .sanxiantai),
                    PlaceSpec(name: String(localized: "池上伯朗大道"), latitude: 23.098, longitude: 121.212,
                              countryCode: "TW", adminArea: String(localized: "台東縣"), locality: String(localized: "池上鄉"),
                              visited: demoDay(2026, 8, 10), quote: "", firstTags: [], photoCount: 1,
                              postcard: .brownAvenue),
                ]
            ),
            TripSpec(
                title: String(localized: "回阿嬤家"),
                start: demoDay(2026, 9, 13), end: demoDay(2026, 9, 13),
                places: [
                    PlaceSpec(name: String(localized: "台南安平"), latitude: 22.996, longitude: 120.160,
                              countryCode: "TW", adminArea: String(localized: "台南市"), locality: String(localized: "安平區"),
                              visited: demoDay(2026, 9, 13), quote: "", firstTags: [], photoCount: 1,
                              postcard: .anpingGrandma),
                ]
            ),
        ]

        for spec in trips {
            let trip = TravelTrip(
                familyId: familyId,
                title: spec.title,
                startDate: spec.start,
                endDate: spec.end,
                participantIds: participants.map(\.id)
            )
            context.insert(trip)
            for (index, p) in spec.places.enumerated() {
                let place = TravelPlace(
                    trip: trip,
                    name: p.name,
                    countryCode: p.countryCode,
                    adminArea: p.adminArea,
                    locality: p.locality,
                    latitude: p.latitude,
                    longitude: p.longitude,
                    visitedAt: p.visited,
                    sortOrder: index,
                    geocodeStatus: .done,
                    firstTags: p.firstTags,
                    quote: p.quote
                )
                context.insert(place)
                let visited = Calendar.current.dateComponents([.year, .month, .day], from: p.visited)
                for k in 0..<p.photoCount {
                    // 拍攝時間：當地 10:00 起每張隔一小時（同地點照片排序用）。
                    // 與匯入路徑同口徑：EXIF 字面「yyyy:MM:dd HH:mm:ss」→ 以 UTC 保存的當地牆鐘
                    //（TravelPhotoMetadata.takenAtLocal），不是 Calendar.current 的本地時間。
                    let literal = String(
                        format: "%04d:%02d:%02d %02d:00:00",
                        visited.year ?? 2025, visited.month ?? 1, visited.day ?? 1, 10 + k
                    )
                    let takenAt = TravelPhotoMetadata.parseExifWallClock(literal)
                    let photo = TravelPhoto(
                        place: place,
                        imageData: demoPostcardData(p.postcard, variant: k),
                        takenAt: takenAt,
                        latitude: p.latitude,
                        longitude: p.longitude,
                        sortOrder: k
                    )
                    context.insert(photo)
                }
            }
        }
    }

    // MARK: 旅行示範照片：插畫明信片（截圖模式專用）

    /// 旅行回憶 demo 的照片主題（一個地點一種）。截圖模式用程式畫的手繪粉彩
    /// 插畫明信片取代漸層色塊：柔和天空漸層＋地面／海面色帶＋一個大的主題
    /// SF Symbol（深紫描邊＋硬陰影，同 Doodle 貼紙）＋星星點點。不用外部圖片、
    /// 不畫人臉、不寫字。主角放在中央 900×900 內——地圖貼紙（44pt）與地點卡
    /// 縮圖都是正方形 scaledToFill，會裁掉左右各 150px。
    enum DemoPostcard: CaseIterable {
        case aquarium       // 美麗海水族館
        case manzamo        // 萬座毛
        case kokusaiStreet  // 那霸國際通
        case sensoji        // 淺草寺
        case uenoZoo        // 上野動物園
        case sanxiantai     // 三仙台
        case brownAvenue    // 池上伯朗大道
        case anpingGrandma  // 台南安平（回阿嬤家）
    }

    static let demoPostcardSize = CGSize(width: 1200, height: 900)

    /// 1200×900 px、JPEG 0.8。`variant` 是同地點第幾張（0 起；奇數換構圖與配色）。
    /// 只用 UIGraphicsImageRenderer／UIImage／CGContext（非 MainActor API），
    /// seedScreenshotDemoData 在哪個 isolation 呼叫都能跑。
    static func demoPostcardData(_ postcard: DemoPostcard, variant: Int) -> Data? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1          // 以像素計，不跟螢幕 @3x
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: demoPostcardSize, format: format)
        let image = renderer.image { ctx in
            PostcardPainter(cg: ctx.cgContext, size: demoPostcardSize)
                .paint(postcard, alternate: variant % 2 == 1)
        }
        return image.jpegData(compressionQuality: 0.8)
    }

    /// 明信片畫筆：配色取自 DoodleTheme 的 shared 粉彩色＋粉紅主題 ink（深紫）。
    private struct PostcardPainter {
        let cg: CGContext
        let size: CGSize

        // DoodleTheme 粉彩色（sharedRed … sharedGold）＋ pink 主題 neutrals
        static let ink = hex(0x4A2F5C)
        static let red = hex(0xF8A5A5)
        static let orange = hex(0xF5C89C)
        static let yellow = hex(0xF7E6A0)
        static let lime = hex(0xC8E6B0)
        static let green = hex(0xA8D8D0)
        static let blue = hex(0xB8D4F0)
        static let purple = hex(0xD4BFED)
        static let pink = hex(0xF5C4DC)
        static let gold = hex(0xE8D090)
        static let paper = hex(0xFFFBF8)
        static let cream = hex(0xFFF0F5)
        static let hotPink = hex(0xFF8FD2)
        static let skyBlue = hex(0xC5EDFF)
        static let peach = hex(0xFFE8D6)
        static let mint = hex(0xC8F0E0)
        static let lilac = hex(0xE8D6F5)
        static let periwinkle = hex(0xD6E4FF)

        static func hex(_ value: UInt32) -> UIColor {
            UIColor(
                red: CGFloat((value >> 16) & 0xFF) / 255,
                green: CGFloat((value >> 8) & 0xFF) / 255,
                blue: CGFloat(value & 0xFF) / 255,
                alpha: 1
            )
        }

        var width: CGFloat { size.width }
        var height: CGFloat { size.height }

        func paint(_ postcard: DemoPostcard, alternate: Bool) {
            cg.setLineJoin(.round)
            cg.setLineCap(.round)
            switch postcard {
            case .aquarium: alternate ? aquariumB() : aquariumA()
            case .manzamo: manzamo()
            case .kokusaiStreet: kokusaiStreet()
            case .sensoji: alternate ? sensojiB() : sensojiA()
            case .uenoZoo: uenoZoo()
            case .sanxiantai: alternate ? sanxiantaiB() : sanxiantaiA()
            case .brownAvenue: brownAvenue()
            case .anpingGrandma: anpingGrandma()
            }
        }

        // MARK: 各地點構圖

        /// 水族館 A：水中藍漸層、黃沙、橘色大魚往左游、氣泡往上冒。
        private func aquariumA() {
            sky(Self.skyBlue, Self.hex(0x8FC6EE))
            symbol("leaf.fill", at: CGPoint(x: 215, y: 690), size: 230, fill: Self.green, rotation: -18)
            symbol("leaf.fill", at: CGPoint(x: 1000, y: 700), size: 190, fill: Self.lime, rotation: 14, flipped: true)
            band(top: 770, amplitude: 14, wavelength: 260, phase: 0.4, fill: Self.yellow)
            symbol("fish.fill", at: CGPoint(x: 590, y: 430), size: 600, fill: Self.orange, rotation: -6)
            bubble(CGPoint(x: 830, y: 250), 30)
            bubble(CGPoint(x: 880, y: 165), 20)
            bubble(CGPoint(x: 905, y: 100), 13)
            bubble(CGPoint(x: 330, y: 230), 17)
            bubble(CGPoint(x: 300, y: 160), 11)
            star(CGPoint(x: 175, y: 150), 36, fill: Self.yellow, rotation: -12)
            star(CGPoint(x: 1045, y: 390), 26, fill: Self.pink, rotation: 10)
            dot(CGPoint(x: 1080, y: 130), 12, fill: Self.paper)
            dot(CGPoint(x: 120, y: 420), 10, fill: Self.pink)
        }

        /// 水族館 B：藍綠深水、紫色大魚往右游＋粉紅小魚、粉色沙地、左側氣泡。
        private func aquariumB() {
            sky(Self.green, Self.hex(0x7FB2DC))
            band(top: 790, amplitude: 12, wavelength: 200, phase: 1.3, fill: Self.pink)
            symbol("leaf.fill", at: CGPoint(x: 1010, y: 690), size: 220, fill: Self.lime, rotation: 16, flipped: true)
            symbol("fish.fill", at: CGPoint(x: 560, y: 390), size: 560, fill: Self.purple, rotation: 5, flipped: true)
            symbol("fish.fill", at: CGPoint(x: 760, y: 700), size: 170, fill: Self.red, rotation: -8)
            symbol("fish.fill", at: CGPoint(x: 290, y: 680), size: 120, fill: Self.yellow, rotation: 6, flipped: true)
            bubble(CGPoint(x: 250, y: 290), 28)
            bubble(CGPoint(x: 215, y: 205), 18)
            bubble(CGPoint(x: 240, y: 135), 12)
            bubble(CGPoint(x: 880, y: 200), 15)
            star(CGPoint(x: 1050, y: 140), 34, fill: Self.yellow, rotation: 14)
            star(CGPoint(x: 140, y: 470), 22, fill: Self.paper, rotation: -8)
            dot(CGPoint(x: 1090, y: 470), 11, fill: Self.pink)
        }

        /// 萬座毛：粉桃夕陽天空、黃色大夕陽、右側綠色斷崖、兩層海浪。
        private func manzamo() {
            sky(Self.pink, Self.orange)
            symbol("sun.horizon.fill", at: CGPoint(x: 560, y: 420), size: 560, fill: Self.yellow, rotation: -3)
            hill(centerX: 1080, baseY: 640, width: 520, height: 230, fill: Self.lime)
            band(top: 600, amplitude: 12, wavelength: 240, phase: 0, fill: Self.blue)
            band(top: 735, amplitude: 14, wavelength: 200, phase: 1.1, fill: Self.green)
            symbol("water.waves", at: CGPoint(x: 330, y: 670), size: 150, fill: Self.paper, rotation: -4)
            symbol("water.waves", at: CGPoint(x: 830, y: 815), size: 140, fill: Self.paper, rotation: 3)
            star(CGPoint(x: 185, y: 140), 32, fill: Self.yellow, rotation: -10)
            star(CGPoint(x: 1010, y: 175), 24, fill: Self.paper, rotation: 12)
            dot(CGPoint(x: 870, y: 95), 11, fill: Self.paper)
            dot(CGPoint(x: 110, y: 330), 9, fill: Self.yellow)
        }

        /// 國際通：粉藍天空、彩旗串、粉紅店面、兩側行道樹、暖色街道。
        private func kokusaiStreet() {
            sky(Self.periwinkle, Self.cream)
            bunting(from: CGPoint(x: -20, y: 70), to: CGPoint(x: 1220, y: 70), sag: 120)
            band(top: 710, amplitude: 6, wavelength: 300, phase: 0, fill: Self.orange)
            symbol("tree.fill", fallback: "leaf.fill", at: CGPoint(x: 190, y: 560), size: 280, fill: Self.lime, rotation: -3)
            symbol("tree.fill", fallback: "leaf.fill", at: CGPoint(x: 1010, y: 570), size: 260, fill: Self.green, rotation: 4)
            symbol("storefront.fill", at: CGPoint(x: 600, y: 490), size: 540, fill: Self.pink, rotation: -3)
            star(CGPoint(x: 150, y: 260), 26, fill: Self.yellow, rotation: -10)
            star(CGPoint(x: 1060, y: 250), 30, fill: Self.hotPink, rotation: 12)
            dot(CGPoint(x: 330, y: 800), 10, fill: Self.paper)
            dot(CGPoint(x: 900, y: 820), 12, fill: Self.yellow)
        }

        /// 淺草寺 A：桃粉天空、紅色大寺、滿天粉紅櫻花點。
        private func sensojiA() {
            sky(Self.peach, Self.hex(0xF5D6F0))
            band(top: 745, amplitude: 8, wavelength: 280, phase: 0.6, fill: Self.lilac)
            symbol("building.columns.fill", at: CGPoint(x: 600, y: 450), size: 560, fill: Self.red, rotation: -2)
            for (x, y, r) in [(180.0, 150.0, 30.0), (330, 90, 22), (880, 110, 26), (1040, 210, 32),
                              (130, 380, 20), (1080, 440, 22), (250, 820, 18), (960, 830, 20)] {
                blossom(CGPoint(x: x, y: y), r)
            }
            dot(CGPoint(x: 470, y: 130), 9, fill: Self.hotPink)
            dot(CGPoint(x: 760, y: 170), 8, fill: Self.pink)
            star(CGPoint(x: 700, y: 820), 22, fill: Self.yellow, rotation: 8)
        }

        /// 淺草寺 B：晴朗藍天、金色寺偏右下、左上一枝櫻花樹枝、花瓣飄落。
        private func sensojiB() {
            sky(Self.periwinkle, Self.cream)
            band(top: 760, amplitude: 10, wavelength: 220, phase: 2.0, fill: Self.pink)
            symbol("building.columns.fill", at: CGPoint(x: 660, y: 500), size: 480, fill: Self.gold, rotation: 3)
            branch(from: CGPoint(x: -30, y: 110), control: CGPoint(x: 260, y: 300), to: CGPoint(x: 520, y: 150))
            for (x, y, r) in [(90.0, 150.0, 30.0), (210, 220, 34), (340, 230, 28), (450, 170, 30),
                              (300, 150, 20), (520, 160, 20)] {
                blossom(CGPoint(x: x, y: y), r)
            }
            for (x, y) in [(260.0, 440.0), (380, 560), (200, 640), (980, 250), (1060, 420)] {
                dot(CGPoint(x: x, y: y), 10, fill: Self.hotPink)
            }
            star(CGPoint(x: 1040, y: 130), 34, fill: Self.yellow, rotation: -12)
        }

        /// 上野動物園：薄荷天空、綠丘、橘色大腳印、白兔、小鳥、腳印步道。
        private func uenoZoo() {
            sky(Self.mint, Self.hex(0xE8F5D4))
            hill(centerX: 280, baseY: 830, width: 820, height: 170, fill: Self.green)
            hill(centerX: 960, baseY: 850, width: 760, height: 140, fill: Self.lime)
            band(top: 800, amplitude: 8, wavelength: 260, phase: 0.2, fill: Self.lime)
            symbol("pawprint.fill", at: CGPoint(x: 560, y: 400), size: 480, fill: Self.orange, rotation: -12)
            symbol("hare.fill", at: CGPoint(x: 930, y: 630), size: 240, fill: Self.paper, rotation: 4)
            symbol("bird.fill", at: CGPoint(x: 950, y: 180), size: 120, fill: Self.blue, rotation: -8)
            symbol("pawprint.fill", at: CGPoint(x: 190, y: 700), size: 70, fill: Self.gold, rotation: 20)
            symbol("pawprint.fill", at: CGPoint(x: 280, y: 610), size: 70, fill: Self.gold, rotation: 10)
            star(CGPoint(x: 170, y: 160), 32, fill: Self.yellow, rotation: 10)
            star(CGPoint(x: 1070, y: 380), 22, fill: Self.pink, rotation: -6)
            dot(CGPoint(x: 400, y: 120), 10, fill: Self.pink)
        }

        /// 三仙台 A：紫粉日出天空、黃色大日出、藍色海面、橘紅八拱橋。
        private func sanxiantaiA() {
            sky(Self.purple, Self.orange)
            symbol("sunrise.fill", at: CGPoint(x: 600, y: 380), size: 520, fill: Self.yellow, rotation: 2)
            band(top: 590, amplitude: 12, wavelength: 230, phase: 0.8, fill: Self.blue)
            archBridge(fromX: 110, toX: 1090, baseY: 790, arches: 5, archHeight: 80, color: Self.red)
            band(top: 800, amplitude: 10, wavelength: 180, phase: 0.2, fill: Self.green)
            star(CGPoint(x: 160, y: 130), 30, fill: Self.paper, rotation: -10)
            star(CGPoint(x: 1050, y: 170), 26, fill: Self.yellow, rotation: 12)
            dot(CGPoint(x: 330, y: 80), 9, fill: Self.paper)
            dot(CGPoint(x: 920, y: 90), 10, fill: Self.pink)
        }

        /// 三仙台 B：白天藍天、右上大太陽、白雲、綠色小島、跨海大拱橋在中央。
        private func sanxiantaiB() {
            sky(Self.blue, Self.skyBlue)
            symbol("sun.max.fill", at: CGPoint(x: 800, y: 220), size: 340, fill: Self.yellow, rotation: 8)
            symbol("cloud.fill", at: CGPoint(x: 330, y: 190), size: 230, fill: Self.paper, rotation: -3)
            hill(centerX: 1010, baseY: 560, width: 420, height: 190, fill: Self.lime)
            band(top: 540, amplitude: 10, wavelength: 260, phase: 1.7, fill: Self.green)
            archBridge(fromX: 170, toX: 1010, baseY: 690, arches: 3, archHeight: 150, color: Self.orange)
            symbol("water.waves", at: CGPoint(x: 330, y: 800), size: 150, fill: Self.paper, rotation: -3)
            symbol("water.waves", at: CGPoint(x: 870, y: 810), size: 130, fill: Self.paper, rotation: 4)
            star(CGPoint(x: 150, y: 420), 24, fill: Self.pink, rotation: 10)
            dot(CGPoint(x: 1090, y: 100), 11, fill: Self.paper)
        }

        /// 伯朗大道：藍天白雲、遠山、綠色稻田、筆直小路、粉紅腳踏車、一棵樹。
        private func brownAvenue() {
            sky(Self.blue, Self.hex(0xE6F3FF))
            symbol("cloud.fill", at: CGPoint(x: 880, y: 160), size: 220, fill: Self.paper, rotation: 4)
            hill(centerX: 260, baseY: 540, width: 700, height: 150, fill: Self.purple)
            hill(centerX: 900, baseY: 540, width: 820, height: 120, fill: Self.lilac)
            band(top: 530, amplitude: 4, wavelength: 400, phase: 0, fill: Self.lime)
            fieldRows(horizon: 535)
            road(horizon: 535, topWidth: 30, bottomWidth: 440, fill: Self.yellow)
            symbol("tree.fill", fallback: "leaf.fill", at: CGPoint(x: 220, y: 430), size: 270, fill: Self.green, rotation: -2)
            symbol("bicycle", at: CGPoint(x: 610, y: 660), size: 500, fill: Self.pink, rotation: -4)
            symbol("leaf.fill", at: CGPoint(x: 1010, y: 690), size: 90, fill: Self.green, rotation: 30)
            star(CGPoint(x: 160, y: 120), 28, fill: Self.yellow, rotation: -8)
            star(CGPoint(x: 1060, y: 360), 22, fill: Self.pink, rotation: 12)
            dot(CGPoint(x: 560, y: 90), 10, fill: Self.paper)
        }

        /// 回阿嬤家（安平）：暖桃天空、紅磚牆地面、奶油色大房子、愛心、榕樹。
        private func anpingGrandma() {
            sky(Self.peach, Self.hex(0xFFD9E4))
            symbol("tree.fill", fallback: "leaf.fill", at: CGPoint(x: 1010, y: 520), size: 300, fill: Self.lime, rotation: 3)
            band(top: 700, amplitude: 5, wavelength: 360, phase: 0.3, fill: Self.red)
            bricks(top: 712)
            symbol("house.fill", at: CGPoint(x: 580, y: 430), size: 540, fill: Self.yellow, rotation: -3)
            symbol("heart.fill", at: CGPoint(x: 830, y: 200), size: 150, fill: Self.hotPink, rotation: 12)
            symbol("heart.fill", at: CGPoint(x: 330, y: 170), size: 80, fill: Self.pink, rotation: -10)
            star(CGPoint(x: 160, y: 300), 30, fill: Self.yellow, rotation: -12)
            star(CGPoint(x: 1070, y: 130), 24, fill: Self.paper, rotation: 8)
            dot(CGPoint(x: 540, y: 110), 10, fill: Self.paper)
            dot(CGPoint(x: 150, y: 560), 9, fill: Self.pink)
        }

        // MARK: 筆觸

        private var inkWidth: CGFloat { 9 }

        /// 整張天空（或水中）上下漸層。
        private func sky(_ top: UIColor, _ bottom: UIColor) {
            guard let gradient = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: [top.cgColor, bottom.cgColor] as CFArray,
                locations: [0, 1]
            ) else { return }
            cg.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: height), options: [])
        }

        /// 從 `top` 到底部的色帶；上緣是正弦波，只描上緣的 ink 線。
        private func band(top: CGFloat, amplitude: CGFloat, wavelength: CGFloat, phase: CGFloat, fill: UIColor) {
            func edgeY(_ x: CGFloat) -> CGFloat { top + amplitude * sin(phase + x / wavelength * 2 * .pi) }
            let edge = CGMutablePath()
            var x: CGFloat = -20
            edge.move(to: CGPoint(x: x, y: edgeY(x)))
            while x <= width + 20 {
                x += 10
                edge.addLine(to: CGPoint(x: x, y: edgeY(x)))
            }
            let area = CGMutablePath()
            area.addPath(edge)
            area.addLine(to: CGPoint(x: width + 20, y: height + 20))
            area.addLine(to: CGPoint(x: -20, y: height + 20))
            area.closeSubpath()
            cg.addPath(area)
            cg.setFillColor(fill.cgColor)
            cg.fillPath()
            cg.addPath(edge)
            cg.setStrokeColor(Self.ink.cgColor)
            cg.setLineWidth(inkWidth)
            cg.strokePath()
        }

        /// 圓頂小丘（二次曲線），填色＋ink 描邊。
        private func hill(centerX: CGFloat, baseY: CGFloat, width w: CGFloat, height h: CGFloat, fill: UIColor) {
            let path = CGMutablePath()
            path.move(to: CGPoint(x: centerX - w / 2, y: baseY + 40))
            path.addLine(to: CGPoint(x: centerX - w / 2, y: baseY))
            path.addQuadCurve(to: CGPoint(x: centerX + w / 2, y: baseY), control: CGPoint(x: centerX, y: baseY - 2 * h))
            path.addLine(to: CGPoint(x: centerX + w / 2, y: baseY + 40))
            path.closeSubpath()
            fillAndStroke(path, fill: fill)
        }

        private func fillAndStroke(_ path: CGPath, fill: UIColor, lineWidth: CGFloat? = nil) {
            cg.addPath(path)
            cg.setFillColor(fill.cgColor)
            cg.setStrokeColor(Self.ink.cgColor)
            cg.setLineWidth(lineWidth ?? inkWidth)
            cg.drawPath(using: .fillStroke)
        }

        /// SF Symbol 貼紙：ink 硬陰影 → 一圈 ink 描邊 → 填色本體。`size` 是長邊像素。
        private func symbol(
            _ name: String,
            fallback: String? = nil,
            at center: CGPoint,
            size: CGFloat,
            fill: UIColor,
            rotation: CGFloat = 0,
            flipped: Bool = false
        ) {
            let config = UIImage.SymbolConfiguration(pointSize: size * 0.7, weight: .bold)
            guard let base = UIImage(systemName: name, withConfiguration: config)
                ?? fallback.flatMap({ UIImage(systemName: $0, withConfiguration: config) }),
                  base.size.width > 0, base.size.height > 0 else { return }
            let aspect = base.size.width / base.size.height
            let drawSize = aspect >= 1
                ? CGSize(width: size, height: size / aspect)
                : CGSize(width: size * aspect, height: size)
            let rect = CGRect(x: -drawSize.width / 2, y: -drawSize.height / 2,
                              width: drawSize.width, height: drawSize.height)
            let inkImage = base.withTintColor(Self.ink, renderingMode: .alwaysOriginal)
            let fillImage = base.withTintColor(fill, renderingMode: .alwaysOriginal)
            let outline = max(5, size * 0.022)
            let shadow = CGSize(width: max(5, size * 0.026), height: max(7, size * 0.036))

            func stamp(_ image: UIImage, offset: CGSize) {
                cg.saveGState()
                cg.translateBy(x: center.x + offset.width, y: center.y + offset.height)
                cg.rotate(by: rotation * .pi / 180)
                if flipped { cg.scaleBy(x: -1, y: 1) }
                image.draw(in: rect)
                cg.restoreGState()
            }

            stamp(inkImage, offset: shadow)
            for i in 0..<16 {
                let angle = CGFloat(i) / 16 * 2 * .pi
                stamp(inkImage, offset: CGSize(width: cos(angle) * outline, height: sin(angle) * outline))
            }
            stamp(fillImage, offset: .zero)
        }

        private func starPath(center: CGPoint, radius: CGFloat, rotation: CGFloat) -> CGPath {
            let path = CGMutablePath()
            for i in 0..<10 {
                let r = i.isMultiple(of: 2) ? radius : radius * 0.48
                let angle = (CGFloat(i) * 36 - 90 + rotation) * .pi / 180
                let point = CGPoint(x: center.x + cos(angle) * r, y: center.y + sin(angle) * r)
                if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
            path.closeSubpath()
            return path
        }

        private func star(_ center: CGPoint, _ radius: CGFloat, fill: UIColor, rotation: CGFloat) {
            fillAndStroke(starPath(center: center, radius: radius, rotation: rotation), fill: fill, lineWidth: 6)
        }

        private func dot(_ center: CGPoint, _ radius: CGFloat, fill: UIColor) {
            let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
            fillAndStroke(CGPath(ellipseIn: rect, transform: nil), fill: fill, lineWidth: 5)
        }

        /// 氣泡：半透明白＋ink 圈＋左上小亮點。
        private func bubble(_ center: CGPoint, _ radius: CGFloat) {
            dot(center, radius, fill: Self.paper.withAlphaComponent(0.55))
            let shine = CGRect(x: center.x - radius * 0.5, y: center.y - radius * 0.55,
                               width: radius * 0.4, height: radius * 0.4)
            cg.setFillColor(UIColor.white.cgColor)
            cg.fillEllipse(in: shine)
        }

        /// 櫻花：五片粉紅花瓣＋黃色花心。
        private func blossom(_ center: CGPoint, _ radius: CGFloat) {
            let petal = radius * 0.5
            for i in 0..<5 {
                let angle = (CGFloat(i) * 72 - 90) * .pi / 180
                let c = CGPoint(x: center.x + cos(angle) * radius * 0.55, y: center.y + sin(angle) * radius * 0.55)
                let rect = CGRect(x: c.x - petal, y: c.y - petal, width: petal * 2, height: petal * 2)
                fillAndStroke(CGPath(ellipseIn: rect, transform: nil),
                              fill: i.isMultiple(of: 2) ? Self.pink : Self.hotPink, lineWidth: 4)
            }
            let core = radius * 0.28
            fillAndStroke(
                CGPath(ellipseIn: CGRect(x: center.x - core, y: center.y - core, width: core * 2, height: core * 2),
                       transform: nil),
                fill: Self.yellow, lineWidth: 4
            )
        }

        /// 櫻花樹枝：粗 ink 曲線。
        private func branch(from start: CGPoint, control: CGPoint, to end: CGPoint) {
            let path = CGMutablePath()
            path.move(to: start)
            path.addQuadCurve(to: end, control: control)
            cg.addPath(path)
            cg.setStrokeColor(Self.ink.cgColor)
            cg.setLineWidth(16)
            cg.strokePath()
        }

        /// 彩旗串：下垂的線＋交錯粉彩三角旗。
        private func bunting(from start: CGPoint, to end: CGPoint, sag: CGFloat) {
            let control = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2 + sag * 2)
            func point(_ t: CGFloat) -> CGPoint {
                let u = 1 - t
                return CGPoint(
                    x: u * u * start.x + 2 * u * t * control.x + t * t * end.x,
                    y: u * u * start.y + 2 * u * t * control.y + t * t * end.y
                )
            }
            let line = CGMutablePath()
            line.move(to: start)
            line.addQuadCurve(to: end, control: control)
            cg.addPath(line)
            cg.setStrokeColor(Self.ink.cgColor)
            cg.setLineWidth(6)
            cg.strokePath()
            let colors = [Self.pink, Self.yellow, Self.blue, Self.lime, Self.purple, Self.orange]
            let count = 11
            for i in 1..<count {
                let t = CGFloat(i) / CGFloat(count)
                let left = point(t - 0.03)
                let right = point(t + 0.03)
                let tip = CGPoint(x: (left.x + right.x) / 2, y: max(left.y, right.y) + 62)
                let flag = CGMutablePath()
                flag.move(to: left)
                flag.addLine(to: right)
                flag.addLine(to: tip)
                flag.closeSubpath()
                fillAndStroke(flag, fill: colors[i % colors.count], lineWidth: 5)
            }
        }

        /// 拱橋：粗 ink 底線＋彩色拱帶（三仙台八拱橋的簡化版）。
        private func archBridge(fromX: CGFloat, toX: CGFloat, baseY: CGFloat, arches: Int, archHeight: CGFloat, color: UIColor) {
            let path = CGMutablePath()
            let span = (toX - fromX) / CGFloat(arches)
            path.move(to: CGPoint(x: fromX, y: baseY))
            for i in 0..<arches {
                let x0 = fromX + CGFloat(i) * span
                path.addQuadCurve(
                    to: CGPoint(x: x0 + span, y: baseY),
                    control: CGPoint(x: x0 + span / 2, y: baseY - archHeight * 2)
                )
            }
            cg.addPath(path)
            cg.setStrokeColor(Self.ink.cgColor)
            cg.setLineWidth(40)
            cg.strokePath()
            cg.addPath(path)
            cg.setStrokeColor(color.cgColor)
            cg.setLineWidth(24)
            cg.strokePath()
        }

        /// 稻田田埂：從地平線往下放射的淡 ink 線。
        private func fieldRows(horizon: CGFloat) {
            cg.setStrokeColor(Self.ink.withAlphaComponent(0.28).cgColor)
            cg.setLineWidth(5)
            let vanishing = CGPoint(x: width / 2, y: horizon - 40)
            for i in -7...7 where i != 0 {
                let bottomX = width / 2 + CGFloat(i) * 190
                let t: CGFloat = 0.12
                cg.move(to: CGPoint(x: vanishing.x + (bottomX - vanishing.x) * t,
                                    y: vanishing.y + (height - vanishing.y) * t))
                cg.addLine(to: CGPoint(x: bottomX, y: height))
            }
            cg.strokePath()
        }

        /// 往地平線收窄的小路（梯形），填色＋ink 描邊。
        private func road(horizon: CGFloat, topWidth: CGFloat, bottomWidth: CGFloat, fill: UIColor) {
            let path = CGMutablePath()
            path.move(to: CGPoint(x: width / 2 - topWidth / 2, y: horizon))
            path.addLine(to: CGPoint(x: width / 2 + topWidth / 2, y: horizon))
            path.addLine(to: CGPoint(x: width / 2 + bottomWidth / 2, y: height + 10))
            path.addLine(to: CGPoint(x: width / 2 - bottomWidth / 2, y: height + 10))
            path.closeSubpath()
            fillAndStroke(path, fill: fill, lineWidth: 7)
        }

        /// 紅磚牆紋：交錯的淡 ink 磚縫。
        private func bricks(top: CGFloat) {
            cg.setStrokeColor(Self.ink.withAlphaComponent(0.3).cgColor)
            cg.setLineWidth(4)
            let rowHeight: CGFloat = 48
            var row = 0
            var y = top + rowHeight
            while y < height + rowHeight {
                cg.move(to: CGPoint(x: 0, y: y))
                cg.addLine(to: CGPoint(x: width, y: y))
                var x: CGFloat = row.isMultiple(of: 2) ? 0 : 60
                while x < width {
                    cg.move(to: CGPoint(x: x, y: y - rowHeight))
                    cg.addLine(to: CGPoint(x: x, y: y))
                    x += 120
                }
                y += rowHeight
                row += 1
            }
            cg.strokePath()
        }
    }

    /// 程式生成 1.2 秒 660Hz 柔和嗶聲的 m4a（AAC 32kbps 單聲道）——
    /// demo 日記的可播放音檔。走與 DiaryRecorderService 相同的
    /// AVAudioFile(forWriting: settings AAC) 直寫路線。
    static func makeDemoToneM4A(duration: TimeInterval = 1.2, frequency: Double = 660) -> Data? {
        let sampleRate = 44_100.0
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else {
            return nil
        }
        let frames = AVAudioFrameCount(duration * sampleRate)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else {
            return nil
        }
        buffer.frameLength = frames
        if let samples = buffer.floatChannelData?[0] {
            for i in 0..<Int(frames) {
                let t = Double(i) / sampleRate
                // 淡入淡出包絡，音量壓低（demo 音不刺耳）
                let envelope = min(1, min(t / 0.05, (duration - t) / 0.2)) * 0.22
                samples[i] = Float(sin(2 * .pi * frequency * t) * envelope)
            }
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("demo-diary-\(UUID().uuidString).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 32_000,
        ]
        do {
            // 寫檔包在獨立 scope：AVAudioFile 釋放時才 flush header。
            let file = try AVAudioFile(forWriting: url, settings: settings)
            try file.write(from: buffer)
        } catch {
            return nil
        }
        let data = try? Data(contentsOf: url)
        try? FileManager.default.removeItem(at: url)
        return data
    }
    #endif
}
