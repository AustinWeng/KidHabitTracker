import SwiftData
import XCTest
@testable import KidHabitTracker

/// 1.17.4：同一個 Apple ID 的重複小孩（`DESIGN_dup_children_guard.md` 第 1 節 (e)）。
///
/// 骨架見 `TimeTravelHarness+Mirror.swift`（G17–G19）。拓撲：建立者 C（`p.creator`，Apple ID＝creatorId，dev-C1）、
/// 同一個 Apple ID 的 iPad I（空 store 用代碼加入，dev-I）、另一個 Apple ID 的成員 M（`p.member`）。
///
///     C ── 私有庫鏡射（mirror）──► I ◄── joinByCode（canonical）
///     │                             │
///     └──── family-<code> ◄─────────┘（同一個 Apple ID，兩台都走建立者路線）
@MainActor
final class TimeTravelDuplicateChildScenarioTests: TimeTravelSyncHarness {

    /// 建立者家庭＋同一個 Apple ID 的 iPad 用代碼加入（還沒有鏡射）。建立者的小孩有照片。
    func bringUpWithIPad(kidStars: Int = 10) async throws -> (p: TimeTravelPair, ipad: TimeTravelDevice, joined: Family) {
        let p = try await bringUp(kidStars: kidStars)
        assignDeviceId("dev-C1", to: p.creator)
        await switchTo(p.creator)
        let kid = try XCTUnwrap(p.creator.kid(p.seed.kidId))
        kid.avatarImageData = Data([0x89, 0x50, 0x4E, 0x47])
        p.creator.context.insert(UserProfile(family: p.creator.family, name: "Ruby", role: .parent,
                                             avatarName: "person.fill"))
        try p.creator.context.save()
        let ipad = try makeDevice("ipad", me: creatorId, role: .member, deviceId: "dev-I")
        let joined = try await joinByCode(on: ipad)
        return (p, ipad, joined)
    }

    // MARK: - 骨架自測

    /// G17＋G18：用代碼加入後再整份鏡射 → I 有兩個 Family，同一個小孩 id 兩列（兩個物件、分屬兩個 Family），
    /// 照片只在鏡射來的那一列。
    func testHarness_mirrorCreatesSameIdDistinctRows() async throws {
        let (p, ipad, joined) = try await bringUpWithIPad()
        let kid = p.seed.kidId
        XCTAssertEqual(families(of: ipad).count, 1, "加入後 I 只有一個 Family")
        XCTAssertEqual(rows(of: kid, on: ipad).count, 1, "加入後 I 有一列")
        XCTAssertNil(rows(of: kid, on: ipad).first?.avatarImageData, "加入的那一列沒有照片（ChildSnap 不帶照片）")

        try mirror(p.creator, into: ipad, scope: .full)
        let fams = families(of: ipad)
        XCTAssertEqual(fams.count, 2, "鏡射後 I 有兩個 Family")
        XCTAssertTrue(fams.contains { $0.id == p.creator.family.id }, "鏡射來的 Family 保留原 id")
        let both = rows(of: kid, on: ipad)
        XCTAssertEqual(both.count, 2, "同一個 id 兩列")
        XCTAssertFalse(both[0] === both[1], "兩個物件")
        XCTAssertEqual(Set(both.compactMap { $0.family?.id }).count, 2, "分屬兩個 Family")
        XCTAssertEqual(both.filter { $0.avatarImageData != nil }.count, 1, "照片只在鏡射來的那一列")
        XCTAssertTrue(both.contains { $0.family === joined }, "加入時建的那一列還在加入的 Family")
        let mirrored = try XCTUnwrap(both.first { $0.family?.id == p.creator.family.id })
        XCTAssertEqual(mirrored.createdAt, try XCTUnwrap(p.creator.kid(kid)).createdAt, "鏡射保留 createdAt")
        XCTAssertEqual((mirrored.assignments ?? []).count, 2, "子孫一起鏡射（指派）")
        XCTAssertEqual((mirrored.assignments ?? []).flatMap { $0.instances ?? [] }.count, 2, "子孫一起鏡射（實例）")

        // .replace：收斂成 source 的樣子，target 的 device.family 物件不失效。
        try mirror(ipad, into: p.creator, scope: .replace)
        XCTAssertEqual(families(of: p.creator).count, 2, ".replace 後 C 和 I 一樣有兩個 Family")
        XCTAssertFalse(p.creator.family.isDeleted, "C 的 device.family 還在")
        XCTAssertEqual(rows(of: kid, on: p.creator).count, 2)
    }

    // MARK: - D0：同 id 防擴散

    /// 1.7 用 `allProfiles` 匯出（跨 Family）時，canonical 會出現同一個小孩 id 兩筆（第二筆是舊副本的星星）。
    /// 現況：建立者的基準 B 取排在後面那筆（`ServerBaseline` 後蓋前）、成員 `apply` 也被後面那筆覆寫 → 星星退回舊值。
    /// 修後：兩台都取 D0 規則的那一筆（星星時鐘最新 → 累積較大 → …），canonical 下一輪只剩一筆。
    func testDuplicateIdSnapshotDoesNotOverwriteStars() async throws {
        let p = try await bringUp(kidStars: 10)
        let kid = p.seed.kidId
        try await writeDuplicateIdV3(kid: kid, staleStars: 7)
        let written = try await serverSnapshot()
        XCTAssertEqual(written.children.filter { $0.id == kid }.count, 2, "前置：canonical 同 id 兩筆")

        try await memberRound(p, "D0-1 成員讀到同 id 兩筆")
        XCTAssertEqual(rows(of: kid, on: p.member).count, 1, "成員本機仍是一列")
        XCTAssertEqual(p.member.stars(kid), 10, "成員本機沒有被後面那筆（舊值 7）覆寫")

        try await creatorRound(p, "D0-2 建立者讀到同 id 兩筆")
        XCTAssertEqual(p.creator.stars(kid), 10, "建立者的基準取 D0 那一筆，不是後面那筆舊值")
        let canonical = try await serverSnapshot()
        XCTAssertEqual(canonical.children.filter { $0.id == kid }.count, 1, "canonical 下一輪只剩一筆")
        let canonicalKid = try await requireServerKid(kid)
        XCTAssertEqual(canonicalKid.currentStars, 10, "canonical 星星 10")

        try await memberRound(p, "D0-3 成員再一輪")
        XCTAssertEqual(p.member.stars(kid), 10)
        XCTAssertEqual(rows(of: kid, on: p.member).count, 1)
    }

    // MARK: - D1：決定性的主家庭

    /// M3：iPad 用代碼加入後，鏡射先把建立者的 Family 帶來（還沒接上小孩）。`@Query` 沒排序，空殼排在前面時
    /// App 拿它跑同步 → 同步把 canonical 合併進空殼、新建一列 K → 小孩接上後 K 三列。
    /// 修後：主家庭永遠不選空殼（有小孩的優先），同一輪改用加入時的 Family，K 只有兩列（之後由合併工具收成一列）。
    func testPartialMirrorRaceMakesThirdCopy() async throws {
        let (p, ipad, joined) = try await bringUpWithIPad()
        let kid = p.seed.kidId
        try mirror(p.creator, into: ipad, scope: .familyShell(nil))
        let shell = try XCTUnwrap(families(of: ipad).first { $0.id == p.creator.family.id }, "空殼到了")
        XCTAssertTrue((shell.profiles ?? []).isEmpty, "前置：空殼沒有任何列")

        // @Query 的列順序：空殼排在前面。
        try await roundWithFamily(ipad, pick: .app([shell, joined]), "M3 鏡射途中 App 選 Family 跑一輪")
        XCTAssertTrue((shell.profiles ?? []).isEmpty, "同步沒有把 canonical 合併進空殼")

        try mirror(p.creator, into: ipad, scope: .linkProfiles(p.creator.family.id))
        XCTAssertEqual(rows(of: kid, on: ipad).count, 2, "鏡射接上後只有兩份（加入的一份＋鏡射的一份），不是三份")

        // D2：合併工具收成一列。
        try await mergeDuplicates(on: ipad)
        try await finishMergePhaseTwo(on: ipad)
        XCTAssertEqual(rows(of: kid, on: ipad).count, 1, "合併後一列")
        XCTAssertNotNil(rows(of: kid, on: ipad).first?.avatarImageData, "照片在")
    }

    // MARK: - D2：合併工具

    /// M1＋M2：同一個 Apple ID 的 iPad 空 store 用代碼加入 → 建立者的 Family 整份鏡射進來 → 兩個 Family、K 兩列。
    /// 合併後：一個非空 Family（建立者那一個）、K 一列、照片在、兩位家長都在保留 Family；I 下一輪照常、canonical 一筆。
    func testMirrorPlusJoinMakesTwoCopies_mergeLeavesOne() async throws {
        let (p, ipad, _) = try await bringUpWithIPad()
        let kid = p.seed.kidId
        try mirror(p.creator, into: ipad, scope: .full)
        XCTAssertEqual(families(of: ipad).count, 2, "前置：兩個 Family")
        XCTAssertEqual(rows(of: kid, on: ipad).count, 2, "前置：K 兩列")

        let scan = DuplicateFamilyDetector.scan(families: families(of: ipad))
        XCTAssertTrue(scan.hasMultipleFamilies, "偵測到同一個家庭多份")
        XCTAssertEqual(scan.duplicateChildren.map(\.childId), [kid], "偵測到 K 有多列")

        try await mergeDuplicates(on: ipad)
        let result = try await finishMergePhaseTwo(on: ipad)
        XCTAssertTrue(result.ran, "第二階段跑了")

        let fams = families(of: ipad)
        XCTAssertEqual(fams.count, 1, "合併後只剩一個 Family")
        let keeper = try XCTUnwrap(fams.first)
        XCTAssertEqual(keeper.id, p.creator.family.id, "保留最早建立的那一個（建立者的）")
        let row = try XCTUnwrap(rows(of: kid, on: ipad).first)
        XCTAssertEqual(rows(of: kid, on: ipad).count, 1, "K 一列")
        XCTAssertNotNil(row.avatarImageData, "照片在")
        XCTAssertEqual(row.currentStars, 10)
        let parents = Set((keeper.profiles ?? []).filter { $0.role == .parent }.map(\.name))
        XCTAssertEqual(parents, ["Ruby", "家長-iPad"], "兩位家長都在保留 Family")
        XCTAssertFalse(DuplicateFamilyDetector.scan(families: fams).needsMerge, "合併後偵測不到重複")
        XCTAssertFalse(keeper.tombstones.contains { $0.id == kid }, "同 id 合併不寫小孩刪除標記")

        try await roundWithFamily(ipad, pick: .primary, "合併後 I 一輪")
        XCTAssertNil(ipad.service.syncError, ipad.service.syncError ?? "")
        let canonical = try await serverSnapshot()
        XCTAssertEqual(canonical.children.filter { $0.id == kid }.count, 1)
        XCTAssertEqual(canonical.children.first { $0.id == kid }?.currentStars, 10, "星星不動")
    }

    /// M4：手機（1.7，同一個 Apple ID）經鏡射收到 iPad 加入時建的 Family（還沒接上小孩），1.7「套用」選到它
    /// （`families.first`）→ 新建一列；小孩接上後 K 三列。1.7 的行為改不了（這條修後仍是三列），合併工具收得掉。
    func testLegacyApplyOnUnlinkedFamilyMakesThirdCopy() async throws {
        let (p, ipad, joined) = try await bringUpWithIPad()
        let kid = p.seed.kidId
        let phone = p.creator
        try mirror(ipad, into: phone, scope: .familyShell(joined.id))
        let shell = try XCTUnwrap(families(of: phone).first { $0.id == joined.id }, "前置：空殼到了手機")
        await switchTo(phone)
        try apply17(try await serverSnapshot(), to: shell, context: phone.context)
        try mirror(ipad, into: phone, scope: .linkProfiles(joined.id))
        XCTAssertEqual(rows(of: kid, on: phone).count, 3, "M4 重現：K 三列（1.7 的行為）")

        try await mergeDuplicates(on: phone)
        try await finishMergePhaseTwo(on: phone)
        XCTAssertEqual(rows(of: kid, on: phone).count, 1, "合併後一列")
        XCTAssertEqual(families(of: phone).count, 1)
        XCTAssertTrue(rows(of: kid, on: phone).first?.family === phone.family, "留在建立者原本的 Family")
        XCTAssertNotNil(rows(of: kid, on: phone).first?.avatarImageData)
    }

    /// 歷史全部搬到保留列：同 id 實例依規則 3 收成一筆、日記／成長／約定搬過去、徽章不重複；第一階段後輸家列
    /// 八種關係全空、還在；第二階段後不見；沒有任何 `.profile` 標記。
    func testMergeMovesHistoryToKeeper() async throws {
        let (p, ipad, joined) = try await bringUpWithIPad()
        let kid = p.seed.kidId
        let today = Calendar.current.startOfDay(for: Date())
        // 建立者那一列（保留列）：多一筆昨天的實例、一筆兌換、一個徽章（早）。
        await switchTo(p.creator)
        let cKid = try XCTUnwrap(p.creator.kid(kid))
        let a1 = try XCTUnwrap(cKid.assignments?.first { $0.template?.id == p.seed.template1 })
        let i3 = TaskInstance(assignment: a1, date: today.addingTimeInterval(-86_400))
        p.creator.context.insert(i3)
        let reward = Reward(family: p.creator.family, title: "貼紙", iconName: "gift.fill", cost: 3, tier: .small)
        p.creator.context.insert(reward)
        let r1 = RewardRedemption(reward: reward, redeemedBy: cKid)
        p.creator.context.insert(r1)
        let badgeEarly = Achievement(child: cKid, badgeId: "first_task")
        badgeEarly.earnedAt = Date().addingTimeInterval(-86_400 * 3)
        p.creator.context.insert(badgeEarly)
        try p.creator.context.save()
        try mirror(p.creator, into: ipad, scope: .full)

        // iPad 加入的那一列（輸家）：同 id 實例 i1 核准、兩筆新實例、日記、成長、約定、同一個徽章（晚）。
        let loser = try XCTUnwrap(rows(of: kid, on: ipad).first { $0.family === joined })
        let la1 = try XCTUnwrap(loser.assignments?.first { $0.template?.id == p.seed.template1 })
        let la2 = try XCTUnwrap(loser.assignments?.first { $0.template?.id == p.seed.template2 })
        let li1 = try XCTUnwrap(la1.instances?.first { $0.id == p.seed.instance1 })
        li1.status = .approved
        li1.reviewedAt = Date()
        li1.updatedAt = Date()
        let i4 = TaskInstance(assignment: la1, date: today.addingTimeInterval(-86_400 * 2))
        let i5 = TaskInstance(assignment: la2, date: today.addingTimeInterval(-86_400 * 2))
        ipad.context.insert(i4)
        ipad.context.insert(i5)
        ipad.context.insert(DiaryEntry(child: loser, text: "今天去公園"))
        ipad.context.insert(GrowthRecord(child: loser, date: Date(), heightCm: 120))
        ipad.context.insert(PenaltyRecord(child: loser, reason: "打人", stars: 1))
        let badgeLate = Achievement(child: loser, badgeId: "first_task")
        ipad.context.insert(badgeLate)
        try ipad.context.save()
        let expectedInstances: Set<UUID> = [p.seed.instance1, p.seed.instance2, i3.id, i4.id, i5.id]

        let outcome = try await mergeDuplicates(on: ipad)
        let keeper = try XCTUnwrap(outcome.replacement(for: loser), "輸家列對到保留列")
        XCTAssertNotNil(keeper.avatarImageData, "保留列是有照片的原列")
        let instances = (keeper.assignments ?? []).flatMap { $0.instances ?? [] } + (keeper.makeupInstances ?? [])
        XCTAssertEqual(instances.count, 5, "實例 5 筆（同 id 收成一筆）")
        XCTAssertEqual(Set(instances.map(\.id)), expectedInstances)
        XCTAssertEqual(instances.first { $0.id == p.seed.instance1 }?.status, .approved, "同 id 實例依規則 3：核准勝")
        XCTAssertEqual((keeper.redemptions ?? []).count, 1, "兌換 1")
        XCTAssertEqual((keeper.diaryEntries ?? []).count, 1, "日記搬過去")
        XCTAssertEqual((keeper.growthRecords ?? []).count, 1, "成長搬過去")
        XCTAssertEqual((keeper.penaltyRecords ?? []).count, 1, "約定搬過去")
        XCTAssertEqual((keeper.achievements ?? []).filter { $0.badgeId == "first_task" }.count, 1, "徽章不重複")
        XCTAssertEqual((keeper.achievements ?? []).first?.earnedAt, badgeEarly.earnedAt, "留 earnedAt 早的")
        XCTAssertFalse(loser.isDeleted, "第一階段後輸家列還在")
        XCTAssertTrue(DuplicateFamilyDetector.relationsAreEmpty(loser), "第一階段後輸家列八種關係全空")
        XCTAssertEqual(rows(of: kid, on: ipad).count, 2)

        try await finishMergePhaseTwo(on: ipad)
        XCTAssertEqual(rows(of: kid, on: ipad).count, 1, "第二階段後輸家列不見")
        XCTAssertEqual((keeper.diaryEntries ?? []).count, 1, "日記還在")
        for family in families(of: ipad) {
            XCTAssertFalse(family.tombstones.contains { $0.kind == Tombstone.Kind.profile.rawValue },
                           "沒有任何 .profile 標記")
        }
    }

    /// 合併後鏡射收斂到建立者那一台（`.replace`），成員（另一個 Apple ID）照常一輪：C 一列、星星不變；
    /// canonical 一筆；M 沒有任何刪除卡、`PendingChildDeletions` 空、星星不變。
    func testSiblingAndMemberConvergeAfterMerge() async throws {
        let (p, ipad, _) = try await bringUpWithIPad()
        let kid = p.seed.kidId
        try mirror(p.creator, into: ipad, scope: .full)
        try await mergeDuplicates(on: ipad)
        try await finishMergePhaseTwo(on: ipad)
        try await roundWithFamily(ipad, pick: .primary, "合併後 I 一輪")

        try mirror(ipad, into: p.creator, scope: .replace)
        XCTAssertEqual(rows(of: kid, on: p.creator).count, 1, "C 一列")
        try await creatorRound(p, "收斂後 C 一輪")
        XCTAssertNil(p.creator.service.syncError, p.creator.service.syncError ?? "")
        XCTAssertEqual(p.creator.stars(kid), 10, "C 星星不變")

        try await memberRound(p, "成員一輪")
        await switchTo(p.member)
        XCTAssertTrue(PendingChildDeletions.ids().isEmpty, "成員沒有等決定的刪除")
        XCTAssertEqual(p.member.stars(kid), 10, "成員星星不變")
        XCTAssertNotNil(p.member.kid(kid), "成員的小孩還在")
        let canonical = try await serverSnapshot()
        XCTAssertEqual(canonical.children.filter { $0.id == kid }.count, 1, "canonical 一筆")
        let log = try await serverDeletionLog()
        XCTAssertFalse(log.contains { $0.entityId.uppercased() == kid.uuidString.uppercased() }, "沒有小孩的刪除紀錄")
    }

    /// 保留誰只看列內容：兩個 store 以不同插入順序建出同樣三列 → 選到同一列（createdAt 最早）；
    /// 三列 createdAt、updatedAt、照片、名字全同時不選、不刪。
    func testKeeperChoiceIsContentOnly() async throws {
        let base = Date().addingTimeInterval(-86_400)
        let k = UUID()
        func build(_ label: String, order: [Int], sameClocks: Bool) throws -> TimeTravelDevice {
            let device = try makeDevice(label, me: creatorId, role: .creator)
            for i in order {
                let row = UserProfile(family: device.family, name: "小倢", role: .child, avatarName: "figure.child")
                row.id = k
                row.createdAt = sameClocks ? base : base.addingTimeInterval(Double(i) * 60)
                row.updatedAt = sameClocks ? base : base.addingTimeInterval(Double(i) * 60)
                row.currentStars = i
                device.context.insert(row)
            }
            try device.context.save()
            return device
        }
        let a = try build("order-a", order: [1, 2, 0], sameClocks: false)
        let b = try build("order-b", order: [2, 0, 1], sameClocks: false)
        let planA = try XCTUnwrap(DuplicateMergePlan.make(scan: DuplicateFamilyDetector.scan(families: families(of: a))))
        let planB = try XCTUnwrap(DuplicateMergePlan.make(scan: DuplicateFamilyDetector.scan(families: families(of: b))))
        XCTAssertEqual(planA.children.first?.keeper.createdAt, base, "A 選 createdAt 最早的那一列")
        XCTAssertEqual(planB.children.first?.keeper.createdAt, base, "B 選同一列")
        XCTAssertEqual(planA.children.first?.keeper.currentStars, planB.children.first?.keeper.currentStars)

        let tie = try build("tie", order: [0, 1, 2], sameClocks: true)
        let scan = DuplicateFamilyDetector.scan(families: families(of: tie))
        XCTAssertEqual(scan.duplicateChildren.first?.rows.count, 3, "偵測得到")
        XCTAssertNil(DuplicateMergePlan.make(scan: scan), "全同時不選、不刪（沒有東西可以合併）")
        let result = DuplicateMergePhaseTwo.runIfDue(context: tie.context, mirroringActive: false,
                                                     directory: mergeDirectory(of: tie))
        XCTAssertFalse(result.ran, "沒有日誌就不刪")
        XCTAssertEqual(rows(of: k, on: tie).count, 3, "三列都在")
    }

    /// K 兩列星星 10／7（時鐘一新一舊），成員有一筆還沒套用的事件 → 合併（預設）→ 建立者一輪：
    /// 本機 10、canonical＝10＋事件、沒有 §4.8 卡、A 只多那一筆。
    func testMergeNeverLosesStars() async throws {
        let (p, ipad, joined) = try await bringUpWithIPad()
        let kid = p.seed.kidId
        try await roundWithFamily(ipad, pick: .primary, "I 加入後第一輪（記錄器啟用）")
        let delta = try await stageTwoStarRowsAndMemberEvent(p, ipad: ipad, joined: joined)
        let appliedBefore = Set(await serverApplied().entries.keys)

        try await mergeDuplicates(on: ipad)
        let keeper = try XCTUnwrap(rows(of: kid, on: ipad).first { $0.avatarImageData != nil })
        XCTAssertEqual(keeper.currentStars, 10, "預設採星星時鐘最新那一列（10），不取 max、不加總")
        try await finishMergePhaseTwo(on: ipad)
        try await roundWithFamily(ipad, pick: .primary, "合併後 I（建立者路線）一輪")
        XCTAssertNil(ipad.service.syncError, ipad.service.syncError ?? "")
        let canonical = try await requireServerKid(kid)
        XCTAssertEqual(canonical.currentStars, 10 + delta, "canonical＝10＋成員事件")
        XCTAssertEqual(rows(of: kid, on: ipad).first?.currentStars, 10 + delta)
        XCTAssertTrue(TimeTravelAdapter.unexplainedChildIds(code: code).isEmpty, "沒有 §4.8 卡")
        let appliedAfter = Set(await serverApplied().entries.keys)
        XCTAssertEqual(appliedAfter.subtracting(appliedBefore).count, 1, "A 只多那一筆")
    }

    /// 同上，家長改選 7：多一筆 `adj:`（−3），canonical＝7＋事件，沒有重複套用。
    func testMergeNeverLosesStars_parentPicksOtherValue() async throws {
        let (p, ipad, joined) = try await bringUpWithIPad()
        let kid = p.seed.kidId
        try await roundWithFamily(ipad, pick: .primary, "I 加入後第一輪（記錄器啟用）")
        let delta = try await stageTwoStarRowsAndMemberEvent(p, ipad: ipad, joined: joined)
        let appliedBefore = Set(await serverApplied().entries.keys)
        let outboxBefore = Set(ipad.outbox.committedEvents(code: code).map(\.id))

        try await mergeDuplicates(on: ipad, pickStars: [kid: DuplicateStarChoice(currentStars: 7, totalStarsEarned: 7)])
        let keeper = try XCTUnwrap(rows(of: kid, on: ipad).first { $0.avatarImageData != nil })
        XCTAssertEqual(keeper.currentStars, 7, "改選 7")
        let adj = ipad.outbox.committedEvents(code: code).filter { !outboxBefore.contains($0.id) }
        XCTAssertEqual(adj.count, 1, "多一筆校正事件")
        XCTAssertTrue(adj.first?.src.hasPrefix("adj:") ?? false, "走校正星星（adj:）")
        XCTAssertEqual(adj.first?.dCur, -3)

        try await finishMergePhaseTwo(on: ipad)
        try await roundWithFamily(ipad, pick: .primary, "合併後 I（建立者路線）一輪")
        let canonical = try await requireServerKid(kid)
        XCTAssertEqual(canonical.currentStars, 7 + delta, "canonical＝7＋成員事件（沒有重複套用）")
        XCTAssertTrue(TimeTravelAdapter.unexplainedChildIds(code: code).isEmpty, "沒有 §4.8 卡")
        let appliedAfter = Set(await serverApplied().entries.keys)
        XCTAssertEqual(appliedAfter.subtracting(appliedBefore).count, 2, "A 多成員那一筆＋校正那一筆")
    }

    /// 第一階段後沒有匯出事件 → 不刪；開始時間早於第一階段的匯出不算；送一個晚於第一階段的成功匯出、過 10 分鐘
    /// → 刪；輸家列若被塞回一筆實例 → 不刪、偵測重新找到它。本機開關關掉 → 整個不跑。
    func testPhaseTwoWaitsForExport() async throws {
        let (p, ipad, joined) = try await bringUpWithIPad()
        let kid = p.seed.kidId
        try mirror(p.creator, into: ipad, scope: .full)
        let loser = try XCTUnwrap(rows(of: kid, on: ipad).first { $0.family === joined })
        try await mergeDuplicates(on: ipad)
        let dir = mergeDirectory(of: ipad)
        let journal = try XCTUnwrap(DuplicateMergeJournal.load(directory: dir))

        var r = DuplicateMergePhaseTwo.runIfDue(context: ipad.context, now: Date().addingTimeInterval(3_600),
                                                mirroringActive: true, directory: dir)
        XCTAssertFalse(r.ran, "沒有匯出事件不刪")
        DuplicateMergePhaseTwo.noteMirrorExport(startedAt: journal.phaseOneAt.addingTimeInterval(-5),
                                                endedAt: journal.phaseOneAt.addingTimeInterval(1),
                                                succeeded: true, directory: dir)
        r = DuplicateMergePhaseTwo.runIfDue(context: ipad.context, now: Date().addingTimeInterval(3_600),
                                            mirroringActive: true, directory: dir)
        XCTAssertFalse(r.ran, "開始時間早於第一階段的匯出不算")
        DuplicateMergePhaseTwo.noteMirrorExport(startedAt: journal.phaseOneAt.addingTimeInterval(1),
                                                endedAt: journal.phaseOneAt.addingTimeInterval(2),
                                                succeeded: false, directory: dir)
        r = DuplicateMergePhaseTwo.runIfDue(context: ipad.context, now: Date().addingTimeInterval(3_600),
                                            mirroringActive: true, directory: dir)
        XCTAssertFalse(r.ran, "失敗的匯出不算")
        DuplicateMergePhaseTwo.noteMirrorExport(startedAt: journal.phaseOneAt.addingTimeInterval(1),
                                                endedAt: journal.phaseOneAt.addingTimeInterval(2),
                                                succeeded: true, directory: dir)
        r = DuplicateMergePhaseTwo.runIfDue(context: ipad.context, now: journal.phaseOneAt.addingTimeInterval(60),
                                            mirroringActive: true, directory: dir)
        XCTAssertFalse(r.ran, "匯出後還沒滿 10 分鐘不刪")

        UserDefaults.standard.set(false, forKey: DuplicateMergePhaseTwo.enabledKey)
        r = DuplicateMergePhaseTwo.runIfDue(context: ipad.context, now: Date().addingTimeInterval(3_600),
                                            mirroringActive: false, directory: dir)
        UserDefaults.standard.removeObject(forKey: DuplicateMergePhaseTwo.enabledKey)
        XCTAssertFalse(r.ran, "本機開關關掉＝整個不跑")

        // 輸家列被塞回一筆實例（例如另一台還沒匯入搬移就新做了一筆）。
        let makeup = TaskInstance(makeupFor: loser, title: "補救", pointValue: 1, date: Date())
        ipad.context.insert(makeup)
        try ipad.context.save()
        r = DuplicateMergePhaseTwo.runIfDue(context: ipad.context, now: Date().addingTimeInterval(3_600),
                                            mirroringActive: true, directory: dir)
        XCTAssertTrue(r.ran, "滿 10 分鐘就跑")
        XCTAssertFalse(loser.isDeleted, "有東西的不刪")
        XCTAssertEqual(rows(of: kid, on: ipad).count, 2)
        XCTAssertTrue(DuplicateFamilyDetector.scan(families: families(of: ipad)).needsMerge, "偵測重新找到它")
        XCTAssertNil(DuplicateMergeJournal.load(directory: dir), "跑完清掉日誌")
    }

    // MARK: - 劇本工具

    /// I 上兩列 K：保留列（鏡射來、有照片）10 顆、時鐘新；輸家列（加入時建的）7 顆、時鐘舊。成員完成一個任務
    /// 並上傳（建立者還沒套用）。回傳成員那一筆事件的星星差額。
    private func stageTwoStarRowsAndMemberEvent(_ p: TimeTravelPair, ipad: TimeTravelDevice,
                                                joined: Family) async throws -> Int {
        let kid = p.seed.kidId
        try mirror(p.creator, into: ipad, scope: .full)
        let keeper = try XCTUnwrap(rows(of: kid, on: ipad).first { $0.family?.id == p.creator.family.id })
        let loser = try XCTUnwrap(rows(of: kid, on: ipad).first { $0.family === joined })
        let clock = keeper.starsUpdatedAt ?? keeper.updatedAt
        loser.currentStars = 7
        loser.totalStarsEarned = 7
        loser.starsUpdatedAt = clock.addingTimeInterval(-3_600)
        loser.updatedAt = clock.addingTimeInterval(-3_600)
        try ipad.context.save()
        XCTAssertEqual(keeper.currentStars, 10, "前置：保留列 10")
        let done = try await completeTask(p.seed.instance1, kid: kid, on: p.member)
        XCTAssertGreaterThan(done.delta, 0, "前置：成員加了星")
        try await memberRound(p, "成員上傳事件")
        return done.delta
    }

    /// 最小的「1.7 套用」替身（L17:SettingsView.swift:1835-1858 的小孩那一段）：依 id、再依名字認領，認領不到就
    /// 新建一列並沿用快照的 id；星星直接寫入、不推時鐘。
    // TODO 合併後改用 +Legacy17（G20 `apply17`，B 負責）
    func apply17(_ snapshot: FamilySnapshotData, to family: Family, context: ModelContext) throws {
        var locals = (family.profiles ?? []).filter { $0.role == .child }
        for snap in snapshot.children {
            let child: UserProfile
            if let id = snap.id, let found = locals.first(where: { $0.id == id }) {
                child = found
            } else if let found = locals.first(where: { $0.name == snap.name }) {
                child = found
            } else {
                child = UserProfile(family: family, name: snap.name, role: .child, avatarName: snap.avatarName)
                context.insert(child)
                if let id = snap.id { child.id = id }
                locals.append(child)
            }
            child.currentStars = snap.currentStars
            child.totalStarsEarned = snap.totalStarsEarned
        }
        try context.save()
    }

    // MARK: - 舊版寫入的最小替身

    /// 最小的「1.7 寫 v3 快照」替身：把目前 canonical 的這個小孩複製一份接在後面（星星是舊值）、拿掉所有時鐘與
    /// v4 欄位、`version` 3，經強制覆寫寫回（ext 欄位保留，同 1.7 的 `saveOverwriting`）。
    // TODO 合併後改用 +Legacy17（G20 `writeLegacyV3`，B 負責）
    func writeDuplicateIdV3(kid: UUID, staleStars: Int) async throws {
        let fields = await gateway.fields(of: familyName)
        let data = try XCTUnwrap(fields["dataJSON"]?.dataValue)
        var json = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        var children = try XCTUnwrap(json["children"] as? [[String: Any]])
        let clockKeys = ["updatedAt", "streakUpdatedAt", "starsUpdatedAt"]
        children = children.map { child in
            var c = child
            for key in clockKeys { c.removeValue(forKey: key) }
            return c
        }
        let index = try XCTUnwrap(children.firstIndex {
            ($0["id"] as? String)?.uppercased() == kid.uuidString.uppercased()
        }, "canonical 有這個小孩")
        var stale = children[index]
        stale["currentStars"] = staleStars
        stale["totalStarsEarned"] = staleStars
        children.append(stale)
        json["children"] = children
        json["version"] = 3
        for key in ["tombstones", "instances", "redemptions", "achievements", "penalties",
                    "penaltyCapEnabled", "penaltyCap", "penaltySettingsUpdatedAt"] {
            json.removeValue(forKey: key)
        }
        let out = try JSONSerialization.data(withJSONObject: json)
        let restore = current?.me
        await gateway.setMe(creatorId)
        try await gateway.saveOverwritingFamilyRecord(name: familyName, fields: [
            "dataJSON": .data(out),
            "updatedAt": .date(Date()),
            "deviceName": .string("legacy-17"),
        ])
        if let restore { await gateway.setMe(restore) }
    }
}
