import Foundation
import SwiftData
#if DEBUG
import AVFoundation
#endif

struct DataSeeder {

    /// Avoid compound symbols like `figure.and.child.holdinghands` — their
    /// internal sublayers (e.g. "child1") can log noisy
    /// "No symbol named … found in system symbol set" warnings on iOS 26.
    static let childAvatars = [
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

    /// WP2（稽核 mirror A7）：同一個 builtinKey 出現兩列以上的等級時收斂成一列。
    ///
    /// 來源：同 Apple ID 的裝置在私有庫鏡射匯入途中冷啟動，Family 到了、等級還沒接上，
    /// `ensureLevelDefinitions` 看到空的就再種一組預設等級；鏡射與家庭快照再把這組重複的
    /// 帶到全家（快照 apply 只能一對一認領，多出來的會變成新列）。
    ///
    /// 只刪「沒被改過的預設等級」（名稱、門檻、圖示都等於出廠值）：
    ///   * 同一組裡有改過的 → 刪掉全部沒改過的，改過的全部留著（不猜哪個才對）；
    ///   * 全都沒改過 → 留 updatedAt 最早的一列（原本那組；同時間比 id），其餘刪掉。
    /// 規則只看列本身的內容，同 Apple ID 的每台裝置各自算都刪同一批；每刪一列就寫 `.level`
    /// 刪除標記，其他 Apple ID 的裝置（含舊版）也會跟著刪，不會再推回來。
    /// 回傳刪掉幾列；有刪才存檔。
    @discardableResult
    static func dedupeBuiltinLevels(for family: Family, in context: ModelContext) -> Int {
        let levels = family.levelDefinitions ?? []
        let groups = Dictionary(grouping: levels.filter { $0.builtinKey != nil }) { $0.builtinKey ?? "" }
        var victims: [LevelDefinition] = []
        for (key, rows) in groups where rows.count > 1 {
            guard let seed = LevelDefinition.defaults.first(where: { $0.key == key }) else { continue }
            let isPristine: (LevelDefinition) -> Bool = { level in
                (level.name == seed.name || level.name == localizedSeedTitle(seed.name))
                    && level.requiredStars == seed.required
                    && level.iconName == seed.icon
            }
            let pristine = rows.filter(isPristine)
            if pristine.count < rows.count {
                victims += pristine
            } else {
                let keeper = rows.min { a, b in
                    if a.updatedAt != b.updatedAt { return a.updatedAt < b.updatedAt }
                    return a.id.uuidString < b.id.uuidString
                }
                victims += rows.filter { $0 !== keeper }
            }
        }
        guard !victims.isEmpty else { return 0 }
        for victim in victims {
            family.appendTombstone(id: victim.id, kind: .level)
            context.delete(victim)
        }
        do {
            try context.save()
        } catch {
            context.rollback()
            print("[DataSeeder] dedupeBuiltinLevels save failed: \(error)")
            return 0
        }
        return victims.count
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
        ("theme_park_day", "遊樂園一日遊", "ticket.fill", 100, .large),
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
        // 1.17：同星數的獎勵依建立時間排（`sortedInCatalogOrder`）。預設獎勵的建立時間明確
        // 照目錄順序各錯開 1 毫秒——不靠時鐘解析度，「選晚餐菜色」一定排在「晚睡 15 分鐘」前面。
        let base = Date()
        for (index, entry) in defaultRewards.enumerated() {
            let reward = Reward(
                family: family,
                title: localizedSeedTitle(entry.title),
                iconName: entry.icon,
                cost: entry.cost,
                tier: entry.tier,
                builtinKey: entry.key
            )
            reward.createdAt = base.addingTimeInterval(Double(index) * 0.001)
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

        /// 依家人順序（插入順序）的小孩，供下方輪替主題色用。
        var demoChildren: [UserProfile] = [jie, pei]

        // 1.17 版面測試：-screenshotExtraChildren=N 多加 N 個小孩（超過 5 只取前 5 個），驗證「誰在使用？」
        // 3 個以上小孩時的分排（ChildCardGridLayout）。整個 seedScreenshotDemoData 已在 #if DEBUG 內。
        if let arg = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("-screenshotExtraChildren=") }),
           let extra = Int(arg.dropFirst("-screenshotExtraChildren=".count)), extra > 0 {
            let extras: [(name: String, icon: String)] = [
                ("小宇", "hare.fill"), ("安安", "tortoise.fill"), ("樂樂", "leaf.fill"),
                ("朵朵", "sun.max.fill"), ("阿寶", "moon.stars.fill"),
            ]
            for (index, item) in extras.prefix(extra).enumerated() {
                let kid = UserProfile(family: family, name: item.name, role: .child, avatarName: item.icon)
                kid.currentStars = 5 * (index + 1)
                kid.birthDate = Calendar.current.date(byAdding: .year, value: -(3 + index), to: Date())
                context.insert(kid)
                demoChildren.append(kid)
            }
        }
        // 1.17：各畫面依建立時間列小孩（`sortedInFamilyOrder`）。示範小孩的建立時間明確錯開
        // 1 秒，家人順序固定是阿倢、沛沛、其餘——不靠時鐘解析度，商店截圖每次都一樣。
        for (offset, child) in demoChildren.enumerated() where offset > 0 {
            child.createdAt = jie.createdAt.addingTimeInterval(TimeInterval(offset))
        }

        // 1.17 第 4 批：選人畫面與家長總覽的小孩卡各用**該小孩自己的**主題色
        //（§3.1 ProfilePickerView／DashboardView）。demo 資料原本不寫
        // `doodlePalette.<id>`，卡片會全部落到預設的粉紅，§5.2 矩陣的
        //「每個小孩各自顏色」就驗不到——這裡依家人順序輪替四色。
        // `-screenshotPalette=` 只覆寫「目前這個人」的色，不會蓋掉這些。
        let demoPalettes = DoodlePalette.allCases
        for (index, kid) in demoChildren.enumerated() {
            UserDefaults.standard.set(
                demoPalettes[index % demoPalettes.count].rawValue,
                forKey: "doodlePalette.\(kid.id.uuidString)"
            )
        }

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

        // 1.17 風格驗收鉤子：-screenshotTaskStates=six 讓阿倢的「今天」頁同時出現
        // 六種任務卡（待完成／已完成／審核中／退回／部分完成／過期），供 §5.2 的
        // 「風格 × 顏色」矩陣一次比對到所有狀態樣式。純 DEBUG 示範資料。
        if ProcessInfo.processInfo.arguments.contains("-screenshotTaskStates=six") {
            let extraStates: [(String, TaskStatus)] = [
                ("take_out_trash", .rejected),
                ("jump_rope", .partial),
                ("pack_schoolbag", .expired),
            ]
            for (key, status) in extraStates {
                guard let template = templates.first(where: { $0.builtinKey == key }) else { continue }
                let assignment = TaskAssignment(template: template, assignedTo: jie, recurrenceRule: .daily)
                context.insert(assignment)
                let instance = TaskInstance(assignment: assignment, date: today)
                instance.status = status
                switch status {
                case .rejected:
                    instance.submittedAt = Calendar.current.date(byAdding: .hour, value: -3, to: Date())
                    instance.reviewedAt = Calendar.current.date(byAdding: .hour, value: -1, to: Date())
                    // 未走 String(localized:)：避免字串目錄被自動擷取出一個只給截圖用的 key。
                    instance.rejectionReason = "垃圾袋還在門口喔，再檢查一次"
                case .partial:
                    instance.submittedAt = Calendar.current.date(byAdding: .hour, value: -4, to: Date())
                    instance.reviewedAt = Calendar.current.date(byAdding: .hour, value: -2, to: Date())
                    instance.pointsAwarded = max(1, template.pointValue / 2)
                default:
                    break
                }
                context.insert(instance)
            }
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
        // 1.17：用獎勵目錄的順序（同星數再比建立時間），核准的那筆每次都是同一個獎勵。
        let picks = demoRedemptionRewards(from: family.rewards ?? [])
        if let cheap = picks.pending {
            let pending = RewardRedemption(reward: cheap, redeemedBy: pei)
            pending.requestedAt = Calendar.current.date(byAdding: .hour, value: -2, to: Date()) ?? Date()
            context.insert(pending)
        }
        if let approvedReward = picks.approved {
            let approved = RewardRedemption(reward: approvedReward, redeemedBy: jie)
            approved.status = .approved
            approved.requestedAt = Calendar.current.date(byAdding: .day, value: -1, to: Date()) ?? Date()
            approved.resolvedAt = approved.requestedAt.addingTimeInterval(3600)
            context.insert(approved)
        }
        if let deniedReward = picks.denied {
            let denied = RewardRedemption(reward: deniedReward, redeemedBy: jie)
            denied.status = .denied
            denied.requestedAt = Calendar.current.date(byAdding: .day, value: -3, to: Date()) ?? Date()
            denied.resolvedAt = denied.requestedAt.addingTimeInterval(3600)
            context.insert(denied)
        }

        // 1.9 約定機制 demo rows（-screenshotAgreement 驗證／行銷截圖用）：
        // 阿倢 1 筆進行中（帶補救任務，今天頁出現 🤝 卡）＋ 1 筆已賺回。
        seedDemoAgreements(for: jie, now: Date(), in: context)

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
        // 日期（不相對今天）、座標為真實地標、照片用漸層 demo 圖、geocodeStatus done。
        seedDemoTrips(familyId: family.id, participants: [jie, pei], in: context)

        try? context.save()
    }

    /// 示範兌換三筆各用哪個獎勵：待審＝目錄第一個、核准＝第三個、拒絕＝第四個。
    ///
    /// 目錄順序＝`sortedInCatalogOrder()`（同星數再比建立時間）。`family.rewards` 的順序是資料庫
    /// 列順序、每次不一定一樣；只照星數排的話，兩個 15 星的預設獎勵誰排第三不固定，核准的那筆
    /// 會在兩者之間跳（1.17 商店截圖）。
    static func demoRedemptionRewards(from rewards: [Reward]) -> (pending: Reward?, approved: Reward?, denied: Reward?) {
        let catalog = rewards.sortedInCatalogOrder()
        return (
            catalog.first,
            catalog.count > 2 ? catalog[2] : nil,
            catalog.count > 3 ? catalog[3] : nil
        )
    }

    /// 1.9 約定機制的示範資料：一筆「今天建立」、進行中的約定（帶今天的補救任務，小孩今天頁
    /// 出現「和爸媽的約定」卡）＋一筆 6 天前、已賺回的約定。
    ///
    /// 1.17：進行中那筆的建立時間原本是「種資料當下減 1 小時」，午夜到凌晨 1 點之間種的會落到
    /// 昨天；今天頁只列今天建立的約定（`AgreementNoticeTracker.isCreatedToday`），約定卡就不見了
    /// （商店截圖 iPad 01 在 0 點後重拍時少了這張卡）。改成不早於今天 00:00。
    static func seedDemoAgreements(
        for child: UserProfile, now: Date, calendar: Calendar = .current, in context: ModelContext
    ) {
        let today = calendar.startOfDay(for: now)
        let makeup = TaskInstance(
            makeupFor: child, title: String(localized: "幫忙擦桌子"), pointValue: 2, date: today
        )
        context.insert(makeup)
        let activePenalty = PenaltyRecord(
            child: child, reason: String(localized: "沒收拾玩具"), stars: 2,
            makeupInstanceId: makeup.id, makeupTitle: makeup.makeupTitle
        )
        let oneHourAgo = calendar.date(byAdding: .hour, value: -1, to: now) ?? now
        activePenalty.createdAt = max(today, oneHourAgo)
        context.insert(activePenalty)

        let redeemedPenalty = PenaltyRecord(
            child: child, reason: String(localized: "賴皮不睡覺"), stars: 1,
            makeupInstanceId: UUID(), makeupTitle: String(localized: "自己收玩具")
        )
        redeemedPenalty.redeemedStars = 1
        redeemedPenalty.statusEnum = .redeemed
        redeemedPenalty.createdAt = calendar.date(byAdding: .day, value: -6, to: now) ?? now
        context.insert(redeemedPenalty)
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
                              firstTags: [String(localized: "第一次看鯨鯊")], photoCount: 2),
                    PlaceSpec(name: String(localized: "萬座毛"), latitude: 26.505, longitude: 127.851,
                              countryCode: "JP", adminArea: String(localized: "沖繩縣"), locality: String(localized: "恩納村"),
                              visited: demoDay(2025, 7, 22), quote: "", firstTags: [], photoCount: 1),
                    PlaceSpec(name: String(localized: "那霸國際通"), latitude: 26.215, longitude: 127.687,
                              countryCode: "JP", adminArea: String(localized: "沖繩縣"), locality: String(localized: "那霸市"),
                              visited: demoDay(2025, 7, 23), quote: "", firstTags: [], photoCount: 1),
                ]
            ),
            TripSpec(
                title: String(localized: "東京春假"),
                start: demoDay(2026, 3, 28), end: demoDay(2026, 4, 2),
                places: [
                    PlaceSpec(name: String(localized: "淺草寺"), latitude: 35.7148, longitude: 139.7967,
                              countryCode: "JP", adminArea: String(localized: "東京都"), locality: String(localized: "台東區"),
                              visited: demoDay(2026, 3, 29), quote: "", firstTags: [], photoCount: 2),
                    PlaceSpec(name: String(localized: "上野動物園"), latitude: 35.7166, longitude: 139.7714,
                              countryCode: "JP", adminArea: String(localized: "東京都"), locality: String(localized: "台東區"),
                              visited: demoDay(2026, 3, 30), quote: "", firstTags: [], photoCount: 1),
                ]
            ),
            TripSpec(
                title: String(localized: "台東暑假"),
                start: demoDay(2026, 8, 8), end: demoDay(2026, 8, 10),
                places: [
                    PlaceSpec(name: String(localized: "三仙台"), latitude: 23.123, longitude: 121.410,
                              countryCode: "TW", adminArea: String(localized: "台東縣"), locality: String(localized: "成功鎮"),
                              visited: demoDay(2026, 8, 9), quote: "", firstTags: [], photoCount: 2),
                    PlaceSpec(name: String(localized: "池上伯朗大道"), latitude: 23.098, longitude: 121.212,
                              countryCode: "TW", adminArea: String(localized: "台東縣"), locality: String(localized: "池上鄉"),
                              visited: demoDay(2026, 8, 10), quote: "", firstTags: [], photoCount: 1),
                ]
            ),
            TripSpec(
                title: String(localized: "回阿嬤家"),
                start: demoDay(2026, 9, 13), end: demoDay(2026, 9, 13),
                places: [
                    PlaceSpec(name: String(localized: "台南安平"), latitude: 22.996, longitude: 120.160,
                              countryCode: "TW", adminArea: String(localized: "台南市"), locality: String(localized: "安平區"),
                              visited: demoDay(2026, 9, 13), quote: "", firstTags: [], photoCount: 1),
                ]
            ),
        ]

        // 行銷截圖：`-screenshotDemoPhotoDir=<dir>` 指到 AppStoreScreenshots/tools/demo_photos
        //（程式生成的風景圖 01.jpg…，依插入順序取用）；沒給或讀不到就用漸層圖。
        var demoPhotoIndex = 0
        let demoPhotoDir = ProcessInfo.processInfo.arguments
            .first(where: { $0.hasPrefix("-screenshotDemoPhotoDir=") })
            .map { String($0.dropFirst("-screenshotDemoPhotoDir=".count)) }
        func nextDemoPhotoData() -> Data? {
            demoPhotoIndex += 1
            if let dir = demoPhotoDir,
               let data = FileManager.default.contents(atPath: "\(dir)/\(String(format: "%02d", demoPhotoIndex)).jpg") {
                return data
            }
            return DiaryComposeView.demoGradientPhotoData()
        }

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
                        imageData: nextDemoPhotoData(),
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
