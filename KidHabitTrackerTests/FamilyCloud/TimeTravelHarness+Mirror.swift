import SwiftData
import XCTest
@testable import KidHabitTracker

// MARK: - 同一個 Apple ID 的私有庫鏡射、多個 Family、用代碼加入（1.17.4，`DESIGN_dup_children_guard.md` 第 4 節 G17–G19）
//
// 既有骨架每台一個 store、一個 `let family`，同 Apple ID 的鏡射只有兩種替身（canonical 合併進空 store、只搬小孩刪除
// 標記）。**模擬不了私有庫把另一台的列（同 id、不同物件）帶進來**，也沒有多個 Family、`families.first` 的不穩定。
// 這裡補三樣：
//
//   G17 mirror(source, into: target, scope:)   在 target 以「同樣的 id、新的物件」複製 source 的列
//       .familyShell(id)   只有 Family 列、沒有任何關係（鏡射途中 Family 先到）
//       .linkProfiles(id)  把 source 那個 Family 的範本／獎勵／等級／小孩與全部子孫補上、接回 target 的同 id Family
//       .full              source 每個 target 還沒有的 Family（同 id）＋全部子孫
//       .replace           鏡射收斂後的狀態：target 的每個 Family 換成 source 的同 id 那一份（同 id 的 Family 物件留著、
//                          內容整份換掉；source 沒有的刪掉；source 多的新建）——`TimeTravelDevice.family` 不會失效
//   G18 joinByCode(on:)   `OnboardingView.joinFamily` 的資料面逐行照抄
//   G19 families(of:)／rows(of:on:)／roundWithFamily(_:pick:)
//
// 日記只複製中繼資料（文字、心情、時間），不複製錄音與照片本體。
// **做不到**：Core Data 匯入的批次與 cascade 順序（設計假設 2，只能實機驗證）。

/// G17 的範圍。
enum MirrorScope {
    /// 只有 Family 列。nil＝source 的 `device.family`。
    case familyShell(UUID?)
    /// 把 source 裡這個 id 的 Family 的內容補上、接回 target 裡同 id 的 Family（通常是先到的空殼）。
    case linkProfiles(UUID)
    case full
    case replace
}

/// G19：這一輪同步用哪一個 Family。
enum FamilyPick {
    /// 指定的那一個（重現「`families.first` 剛好選到它」）。
    case exact(Family)
    /// App 從 `@Query` 結果（順序＝`order`）選的那一個——和產品碼同一條規則（`appChoice`）。
    case app([Family])
    /// 這台 store 裡的所有 Family，以產品碼的規則選。
    case primary
}

@MainActor
extension TimeTravelSyncHarness {

    // MARK: - G19：多 Family 的裝置

    /// 這台 store 裡所有的 Family（不排序，順序＝資料庫的列順序，和 `@Query` 一樣不穩定）。
    func families(of device: TimeTravelDevice) -> [Family] {
        (try? device.context.fetch(FetchDescriptor<Family>())) ?? []
    }

    /// 這台 store 裡 id＝`kidId` 的所有小孩列（跨 Family）。
    func rows(of kidId: UUID, on device: TimeTravelDevice) -> [UserProfile] {
        let all = (try? device.context.fetch(FetchDescriptor<UserProfile>())) ?? []
        return all.filter { $0.id == kidId }
    }

    /// 和產品碼同一條「App 選哪個 Family」的規則（1.17.4 D1 起＝`Array<Family>.primary`；1.17.3 以前是
    /// `families.first`：`@Query` 沒排序，選到哪個看列順序）。
    func appChoice(_ order: [Family]) -> Family? {
        order.primary
    }

    /// 一輪 `syncAndWait`，但 Family 由 `pick` 決定（`profiles` 一律傳那個 Family 自己的列）。
    @discardableResult
    func roundWithFamily(_ device: TimeTravelDevice, pick: FamilyPick, _ label: String) async throws -> Bool {
        await switchTo(device)
        let family: Family
        switch pick {
        case .exact(let chosen):
            family = chosen
        case .app(let order):
            family = try XCTUnwrap(appChoice(order), "\(label)：App 選得到 Family")
        case .primary:
            family = try XCTUnwrap(appChoice(families(of: device)), "\(label)：App 選得到 Family")
        }
        let result = await device.service.syncAndWait(family: family, profiles: family.profiles ?? [],
                                                      context: device.context)
        print("[TIME-TRAVEL] 第 \(String(format: "%.1f", day)) 天 \(label)：\(device.label)（Family \(family.id.uuidString.prefix(8))，"
              + "\((family.profiles ?? []).count) 列）回傳＝\(result) route＝\(device.service.twoWaySyncRoute?.diagnosticName ?? "nil") "
              + "syncError＝\(device.service.syncError ?? "-") creatorDiag＝\(device.service.creatorRoundDiagnostic ?? "-")")
        return result
    }

    // MARK: - G18：用代碼加入

    /// `OnboardingView.joinFamily` 的資料面（`ProfilePickerView.swift` 的 joinFamily 第 1–4 步）：新 Family＋家長＋
    /// `mergeRemote`（canonical）＋寫代碼＋角色 member。
    ///
    /// 這台 store 只有 `makeDevice` 建的那個空 Family（沒有任何列）時，**就用它當加入時新建的 Family**（同名、PIN 0000，
    /// 等於 joinFamily 第 1 步；`TimeTravelDevice.family` 是 `let`，空 store 的裝置做不出來）；store 裡已經有別的東西時
    /// 另建一個 Family（可對已有 Family 的 store 呼叫）。回傳加入時建的 Family。
    @discardableResult
    func joinByCode(on device: TimeTravelDevice, parentName: String = "家長-iPad") async throws -> Family {
        await switchTo(device)
        let snapshot = try await serverSnapshot()
        let all = families(of: device)
        let family: Family
        if all.count == 1, all[0] === device.family, (device.family.profiles ?? []).isEmpty,
           (device.family.taskTemplates ?? []).isEmpty {
            family = device.family
            family.name = snapshot.familyName
        } else {
            family = Family(name: snapshot.familyName, parentPIN: "0000")
            device.context.insert(family)
        }
        let parent = UserProfile(family: family, name: parentName, role: .parent, avatarName: "person.fill")
        device.context.insert(parent)
        try SnapshotMergeService.mergeRemote(snapshot, into: family, context: device.context)
        UserDefaults.standard.set(code, forKey: "familyCode")
        FamilyRoleStore.set(.member)
        try device.context.save()
        return family
    }

    // MARK: - G17：私有庫鏡射

    /// 在 `target` 的 store 以**同樣的 id 新建物件**複製 `source` 的列（見檔頭）。
    func mirror(_ source: TimeTravelDevice, into target: TimeTravelDevice, scope: MirrorScope) throws {
        let ctx = target.context
        switch scope {
        case .familyShell(let id):
            let src = try XCTUnwrap(families(of: source).first { $0.id == (id ?? source.family.id) }, "source 有這個 Family")
            ctx.insert(copyFamilyRow(src))
        case .linkProfiles(let id):
            let src = try XCTUnwrap(families(of: source).first { $0.id == id }, "source 有這個 Family")
            let dst = try XCTUnwrap(families(of: target).first { $0.id == id }, "target 已有同 id 的 Family（先 .familyShell）")
            copyContents(of: src, into: dst, context: ctx)
        case .full:
            let existing = Set(families(of: target).map(\.id))
            for src in families(of: source) where !existing.contains(src.id) {
                let dst = copyFamilyRow(src)
                ctx.insert(dst)
                copyContents(of: src, into: dst, context: ctx)
            }
        case .replace:
            let sources = families(of: source)
            let sourceIds = Set(sources.map(\.id))
            for dst in families(of: target) where !sourceIds.contains(dst.id) {
                XCTAssertFalse(dst === target.family, ".replace 不能刪掉 target 的 device.family")
                ctx.delete(dst)
            }
            for src in sources {
                if let dst = families(of: target).first(where: { $0.id == src.id }) {
                    clearContents(of: dst, context: ctx)
                    copyFamilyFields(from: src, to: dst)
                    copyContents(of: src, into: dst, context: ctx)
                } else {
                    let dst = copyFamilyRow(src)
                    ctx.insert(dst)
                    copyContents(of: src, into: dst, context: ctx)
                }
            }
        }
        try ctx.save()
    }

    /// 建立者家庭＋同一個 Apple ID 的 iPad 用代碼加入（還沒有鏡射）。建立者的小孩有照片。
    func bringUpWithIPad(kidStars: Int = 10) async throws -> (p: TimeTravelPair, ipad: TimeTravelDevice, joined: Family) {
        let p = try await bringUp(kidStars: kidStars)
        assignDeviceId("dev-C1", to: p.creator)
        await switchTo(p.creator)
        let kid = try XCTUnwrap(p.creator.kid(p.seed.kidId))
        kid.avatarImageData = Data([0x89, 0x50, 0x4E, 0x47])
        p.creator.context.insert(UserProfile(family: p.creator.family, name: "媽媽", role: .parent,
                                             avatarName: "person.fill"))
        try p.creator.context.save()
        let ipad = try makeDevice("ipad", me: creatorId, role: .member, deviceId: "dev-I")
        let joined = try await joinByCode(on: ipad)
        return (p, ipad, joined)
    }

    // MARK: - G21：合併工具的資料面

    /// 第二階段的本機開關（1.17.4 審查補修起預設關閉）：測試要跑第二階段時打開，測試結束清掉。
    func enablePhaseTwoForTest() {
        UserDefaults.standard.set(true, forKey: DuplicateMergePhaseTwo.enabledKey)
        let clear: @MainActor @Sendable () throws -> Void = {
            UserDefaults.standard.removeObject(forKey: DuplicateMergePhaseTwo.enabledKey)
        }
        addTeardownBlock(clear)
    }

    /// 這台的合併日誌與備份目錄（產品碼預設在 Application Support；測試給每台自己的目錄）。
    func mergeDirectory(of device: TimeTravelDevice) -> URL {
        device.directory.appendingPathComponent("duplicate-merge", isDirectory: true)
    }

    /// 合併卡［合併］的資料面：偵測 → 計畫 → 家長 PIN（群組裡任一個 Family 的密碼）→ 第一階段。
    @discardableResult
    func mergeDuplicates(on device: TimeTravelDevice, pickStars: [UUID: DuplicateStarChoice] = [:],
                         pin: String = "0000") async throws -> DuplicateMergeOutcome {
        await switchTo(device)
        let scan = DuplicateFamilyDetector.scan(families: families(of: device))
        let plan = try XCTUnwrap(DuplicateMergePlan.make(scan: scan), "\(device.label)：有東西可以合併")
        // 產品碼只有 PIN 閘門鑄造憑證；測試在這裡代替閘門驗（群組裡任一份的 PIN）。
        let proof = try XCTUnwrap(plan.familiesForPIN.lazy.compactMap { ParentPINProof.verify(pin: pin, family: $0) }.first,
                                  "\(device.label)：PIN 通過")
        return try DuplicateFamilyMerge.runPhaseOne(plan, proof: proof, starChoices: pickStars, code: code,
                                                    context: device.context,
                                                    backupDirectory: mergeDirectory(of: device),
                                                    journalDirectory: mergeDirectory(of: device))
    }

    /// 第二階段：`simulateExport` 時先送一個「開始時間晚於第一階段」的成功匯出事件，再以「10 分鐘之後」的時間
    /// 檢查（等於把日誌時間往回推）。鏡射視為開著（要等匯出）。
    @discardableResult
    func finishMergePhaseTwo(on device: TimeTravelDevice, simulateExport: Bool = true) async throws
        -> DuplicateMergePhaseTwo.Result {
        await switchTo(device)
        enablePhaseTwoForTest()
        let dir = mergeDirectory(of: device)
        let journal = try XCTUnwrap(DuplicateMergeJournal.load(directory: dir), "\(device.label)：有合併日誌")
        if simulateExport {
            DuplicateMergePhaseTwo.noteMirrorExport(startedAt: journal.phaseOneAt.addingTimeInterval(1),
                                                    endedAt: journal.phaseOneAt.addingTimeInterval(2),
                                                    succeeded: true, directory: dir)
        }
        return DuplicateMergePhaseTwo.runIfDue(context: device.context,
                                               now: Date().addingTimeInterval(DuplicateMergePhaseTwo.delay + 60),
                                               mirroringActive: true, directory: dir)
    }

    // MARK: - 複製（內部）

    private func copyFamilyRow(_ src: Family) -> Family {
        let dst = Family(name: src.name, parentPIN: "0000")
        copyFamilyFields(from: src, to: dst)
        return dst
    }

    private func copyFamilyFields(from src: Family, to dst: Family) {
        dst.id = src.id
        dst.name = src.name
        dst.parentPIN = src.parentPIN
        dst.parentPINSalt = src.parentPINSalt
        dst.createdAt = src.createdAt
        dst.dailyCompletionBonusEnabled = src.dailyCompletionBonusEnabled
        dst.dailyCompletionBonusStars = src.dailyCompletionBonusStars
        dst.dailyPenaltyCapEnabled = src.dailyPenaltyCapEnabled
        dst.dailyPenaltyCap = src.dailyPenaltyCap
        dst.penaltySettingsUpdatedAt = src.penaltySettingsUpdatedAt
        dst.tombstonesData = src.tombstonesData
        dst.travelShareURL = src.travelShareURL
        dst.travelShareUpdatedAt = src.travelShareUpdatedAt
        dst.travelShareGeneration = src.travelShareGeneration
        dst.travelOwnerRecordName = src.travelOwnerRecordName
    }

    private func clearContents(of family: Family, context: ModelContext) {
        for p in family.profiles ?? [] { context.delete(p) }
        for t in family.taskTemplates ?? [] { context.delete(t) }
        for r in family.rewards ?? [] { context.delete(r) }
        for l in family.levelDefinitions ?? [] { context.delete(l) }
    }

    private func copyContents(of src: Family, into dst: Family, context ctx: ModelContext) {
        var templates: [UUID: TaskTemplate] = [:]
        for t in src.taskTemplates ?? [] {
            let n = TaskTemplate(family: dst, title: t.title, taskDescription: t.taskDescription, iconName: t.iconName,
                                 category: t.category, difficulty: t.difficulty, requiresProof: t.requiresProof,
                                 sortOrder: t.sortOrder, builtinKey: t.builtinKey)
            n.id = t.id
            n.pointValue = t.pointValue
            n.isActive = t.isActive
            n.createdAt = t.createdAt
            n.updatedAt = t.updatedAt
            ctx.insert(n)
            templates[t.id] = n
        }
        var rewards: [UUID: Reward] = [:]
        for r in src.rewards ?? [] {
            let n = Reward(family: dst, title: r.title, rewardDescription: r.rewardDescription, iconName: r.iconName,
                           cost: r.cost, tier: r.tier, sortOrder: r.sortOrder, builtinKey: r.builtinKey)
            n.id = r.id
            n.isActive = r.isActive
            n.createdAt = r.createdAt
            n.updatedAt = r.updatedAt
            ctx.insert(n)
            rewards[r.id] = n
        }
        for l in src.levelDefinitions ?? [] {
            let n = LevelDefinition(family: dst, order: l.order, name: l.name, requiredStars: l.requiredStars,
                                    iconName: l.iconName, builtinKey: l.builtinKey)
            n.id = l.id
            n.updatedAt = l.updatedAt
            ctx.insert(n)
        }
        for p in src.profiles ?? [] {
            copyProfile(p, into: dst, templates: templates, rewards: rewards, context: ctx)
        }
    }

    private func copyProfile(_ p: UserProfile, into family: Family, templates: [UUID: TaskTemplate],
                             rewards: [UUID: Reward], context ctx: ModelContext) {
        let n = UserProfile(family: family, name: p.name, role: p.role, avatarName: p.avatarName, birthDate: p.birthDate)
        n.id = p.id
        n.avatarImageData = p.avatarImageData
        n.gender = p.gender
        n.totalStarsEarned = p.totalStarsEarned
        n.currentStars = p.currentStars
        n.createdAt = p.createdAt
        n.updatedAt = p.updatedAt
        n.starsUpdatedAt = p.starsUpdatedAt
        ctx.insert(n)

        for a in p.assignments ?? [] {
            guard let srcTemplate = a.template, let template = templates[srcTemplate.id] else { continue }
            let na = TaskAssignment(template: template, assignedTo: n, recurrenceRule: a.recurrenceRule,
                                    startDate: a.startDate, endDate: a.endDate)
            na.id = a.id
            na.recurrenceRuleRaw = a.recurrenceRuleRaw
            na.isActive = a.isActive
            na.createdAt = a.createdAt
            na.updatedAt = a.updatedAt
            ctx.insert(na)
            for i in a.instances ?? [] {
                let ni = TaskInstance(assignment: na, date: i.date)
                copyInstanceFields(from: i, to: ni)
                ctx.insert(ni)
            }
        }
        for i in p.makeupInstances ?? [] {
            let ni = TaskInstance(makeupFor: n, title: i.makeupTitle, pointValue: i.makeupPointValue, date: i.date)
            copyInstanceFields(from: i, to: ni)
            ctx.insert(ni)
        }
        if let s = p.streakRecord {
            let ns = StreakRecord(child: n)
            ns.id = s.id
            ns.currentStreak = s.currentStreak
            ns.longestStreak = s.longestStreak
            ns.lastCompletedDate = s.lastCompletedDate
            ns.lastDailyBonusDate = s.lastDailyBonusDate
            ns.lastDailyBonusAmount = s.lastDailyBonusAmount
            ns.bonusHistory = s.bonusHistory
            ns.updatedAt = s.updatedAt
            ctx.insert(ns)
            n.streakRecord = ns
        }
        for a in p.achievements ?? [] {
            let na = Achievement(child: n, badgeId: a.badgeId)
            na.id = a.id
            na.earnedAt = a.earnedAt
            ctx.insert(na)
        }
        for r in p.redemptions ?? [] {
            let nr = RewardRedemption(redeemedBy: n, rewardTitleSnapshot: r.rewardTitleSnapshot)
            nr.id = r.id
            nr.reward = r.reward.flatMap { rewards[$0.id] }
            nr.status = r.status
            nr.pointsSpent = r.pointsSpent
            nr.requestedAt = r.requestedAt
            nr.resolvedAt = r.resolvedAt
            nr.updatedAt = r.updatedAt
            ctx.insert(nr)
        }
        for g in p.growthRecords ?? [] {
            let ng = GrowthRecord(child: n, date: g.date, heightCm: g.heightCm, weightKg: g.weightKg, note: g.note)
            ng.id = g.id
            ng.date = g.date
            ng.createdAt = g.createdAt
            ng.updatedAt = g.updatedAt
            ctx.insert(ng)
        }
        for r in p.penaltyRecords ?? [] {
            let nr = PenaltyRecord(child: n, reason: r.reason, stars: r.stars, makeupInstanceId: r.makeupInstanceId,
                                   makeupTitle: r.makeupTitle)
            nr.id = r.id
            nr.redeemedStars = r.redeemedStars
            nr.status = r.status
            nr.createdAt = r.createdAt
            nr.updatedAt = r.updatedAt
            ctx.insert(nr)
        }
        for d in p.diaryEntries ?? [] {
            let nd = DiaryEntry(child: n, text: d.text, audioDuration: d.audioDuration)
            nd.id = d.id
            nd.date = d.date
            nd.mood = d.mood
            nd.createdAt = d.createdAt
            nd.updatedAt = d.updatedAt
            ctx.insert(nd)
        }
    }

    private func copyInstanceFields(from i: TaskInstance, to n: TaskInstance) {
        n.id = i.id
        n.date = i.date
        n.status = i.status
        n.submittedAt = i.submittedAt
        n.reviewedAt = i.reviewedAt
        n.proofPhotoPath = i.proofPhotoPath
        n.rejectionReason = i.rejectionReason
        n.pointsAwarded = i.pointsAwarded
        n.createdAt = i.createdAt
        n.updatedAt = i.updatedAt
        n.isMakeup = i.isMakeup
        n.makeupTitle = i.makeupTitle
        n.makeupPointValue = i.makeupPointValue
    }
}
