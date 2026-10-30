import XCTest
@testable import KidHabitTracker

/// 1.17 第 5 個 PR：§6.1 的偵測（設計 SYNC_PR5_DESIGN.md §4.1）。
///
/// 四類各有測試，三種「不列入比對」各有測試，另外釘住兩件事：
/// * 捨棄清單**只收「只有這台有」**（§6.2 第 2 步）；
/// * 清單不是永久黑名單（F20）——捨棄之後又被家長改新的那一版會再被列出來。
final class LegacyChangeScannerTests: XCTestCase {

    private let now = Date(timeIntervalSinceReferenceDate: 780_000_000)
    private var older: Date { now.addingTimeInterval(-7200) }
    private var newer: Date { now.addingTimeInterval(3600) }

    // MARK: - 類別 1：只有這台有

    func testLocalOnlyEntitiesAreListedAndOnlyTheyEnterTheDiscardList() {
        let templateId = UUID(), rewardId = UUID(), sharedId = UUID()
        let local = makeSnap(
            templates: [template(templateId, "收玩具", updatedAt: newer),
                        template(sharedId, "刷牙", updatedAt: older)],
            rewards: [reward(rewardId, "公園", updatedAt: newer)]
        )
        let canonical = makeSnap(templates: [template(sharedId, "刷牙", updatedAt: older)])

        let report = scan(local: local, canonical: canonical)

        XCTAssertEqual(Set(report.localOnly.map(\.title)), ["收玩具", "公園"])
        XCTAssertTrue(report.locallyEdited.isEmpty)
        XCTAssertTrue(report.locallyDeleted.isEmpty)

        // §6.2 第 2 步：清單只收「只有這台有」，而且版本是捨棄當下的 updatedAt。
        let list = LegacyChangeScanner.discardList(from: report)
        XCTAssertEqual(Set(list.entries.map(\.id)), [templateId, rewardId])
        XCTAssertEqual(list.entries.first { $0.id == templateId }?.discardedVersion, newer)
        XCTAssertEqual(list.entries.first { $0.id == templateId }?.kind, DiscardedEntry.Kind.template)
    }

    /// canonical 已經有這個實體的刪除標記＝「別人刪了、這台還留著」，不是「這台新增的」。
    func testEntityDeletedOnCanonicalIsNotCountedAsLocalOnly() {
        let id = UUID()
        let local = makeSnap(rewards: [reward(id, "冰淇淋", updatedAt: newer)])
        let canonical = makeSnap(tombstones: [tomb(id, .reward, at: now)])

        let report = scan(local: local, canonical: canonical)

        XCTAssertTrue(report.localOnly.isEmpty, "canonical 的標記會在第 3 步把它收掉，不必列成捨棄")
        XCTAssertTrue(LegacyChangeScanner.discardList(from: report).isEmpty)
    }

    // MARK: - 類別 2：這台改得比較新

    func testLocallyEditedNeedsBothANewerTimestampAndRealContentChange() {
        let changed = UUID(), sameContent = UUID(), olderLocal = UUID()
        let local = makeSnap(templates: [
            .init(id: changed, title: "刷牙", taskDescription: nil, iconName: "circle",
                  category: "chores", difficulty: "easy", pointValue: 3,
                  requiresProof: false, sortOrder: 0, updatedAt: newer),
            template(sameContent, "洗手", updatedAt: newer),      // 只有時間戳比較新
            template(olderLocal, "掃地", updatedAt: older),       // 內容不同但比較舊
        ])
        let canonical = makeSnap(templates: [
            template(changed, "刷牙", updatedAt: older),           // pointValue 1
            template(sameContent, "洗手", updatedAt: older),
            .init(id: olderLocal, title: "掃地", taskDescription: nil, iconName: "circle",
                  category: "chores", difficulty: "easy", pointValue: 9,
                  requiresProof: false, sortOrder: 0, updatedAt: newer),
        ])

        let report = scan(local: local, canonical: canonical)

        XCTAssertEqual(report.locallyEdited.map(\.id), [changed])
        XCTAssertEqual(report.locallyEdited.first?.detail, "點數 1 → 3")
        XCTAssertTrue(report.localOnly.isEmpty)
        // 「這台改過」是全家共用的實體：**不進捨棄清單**（第 3 步會退回 canonical 的值）。
        XCTAssertTrue(LegacyChangeScanner.discardList(from: report).isEmpty)
    }

    // MARK: - 類別 3：這台刪了、別人還在

    func testLocallyDeletedIsListedWithTheCanonicalTitle() {
        let deleted = UUID(), alsoDeletedOnCanonical = UUID()
        let local = makeSnap(tombstones: [tomb(deleted, .reward, at: now),
                                          tomb(alsoDeletedOnCanonical, .template, at: now)])
        let canonical = makeSnap(
            templates: [template(alsoDeletedOnCanonical, "餵魚", updatedAt: older)],
            rewards: [reward(deleted, "冰淇淋", updatedAt: older)],
            tombstones: [tomb(alsoDeletedOnCanonical, .template, at: older)]
        )

        let report = scan(local: local, canonical: canonical)

        XCTAssertEqual(report.locallyDeleted.map(\.title), ["冰淇淋"],
                       "兩邊都有標記的那一筆不是差異")
        XCTAssertTrue(LegacyChangeScanner.discardList(from: report).isEmpty,
                      "這台刪掉的也不進清單——第 3 步會從 canonical 重建")
    }

    // MARK: - 類別 4：星星

    func testStarDiffCarriesBothNumbers() {
        let kid = UUID(), sameKid = UUID()
        let local = makeSnap(children: [child(kid, "小倢", stars: 42, total: 210, updatedAt: older),
                                        child(sameKid, "沛沛", stars: 5, total: 5, updatedAt: older)])
        let canonical = makeSnap(children: [child(kid, "小倢", stars: 37, total: 205, updatedAt: older),
                                            child(sameKid, "沛沛", stars: 5, total: 5, updatedAt: older)])

        let report = scan(local: local, canonical: canonical)

        XCTAssertEqual(report.starDiffs.count, 1)
        let diff = try? XCTUnwrap(report.starDiffs.first)
        XCTAssertEqual(diff?.childName, "小倢")
        XCTAssertEqual(diff?.localStars, 42)
        XCTAssertEqual(diff?.canonicalStars, 37)
        XCTAssertEqual(diff?.localTotal, 210)
        XCTAssertEqual(diff?.canonicalTotal, 205)
        XCTAssertTrue(LegacyChangeScanner.discardList(from: report).isEmpty, "星星不寫任何 id")
        // 1.17.1「保留這台多出的星星」：這台比較多 → 可保留，差額 42−37、210−205。
        XCTAssertEqual(diff?.canKeepLocalStars, true)
        XCTAssertEqual(diff?.keepCurrentDelta, 5)
        XCTAssertEqual(diff?.keepTotalDelta, 5)
        XCTAssertTrue(report.hasKeepableStars)
    }

    /// 1.17.1：保留的差額只補、絕不扣——這台比較少的小孩不能保留；累積星星只加不減。
    func testStarDiffKeepDeltasNeverSubtract() {
        let more = UUID(), fewer = UUID(), totalOnly = UUID(), lowerTotal = UUID()
        let local = makeSnap(children: [child(more, "小倢", stars: 42, total: 60, updatedAt: older),
                                        child(fewer, "沛沛", stars: 30, total: 40, updatedAt: older),
                                        child(totalOnly, "小寶", stars: 10, total: 90, updatedAt: older),
                                        child(lowerTotal, "阿弟", stars: 12, total: 70, updatedAt: older)])
        let canonical = makeSnap(children: [child(more, "小倢", stars: 37, total: 50, updatedAt: older),
                                            child(fewer, "沛沛", stars: 37, total: 50, updatedAt: older),
                                            child(totalOnly, "小寶", stars: 10, total: 80, updatedAt: older),
                                            child(lowerTotal, "阿弟", stars: 10, total: 80, updatedAt: older)])

        let report = scan(local: local, canonical: canonical)
        let byId = Dictionary(uniqueKeysWithValues: report.starDiffs.map { ($0.id, $0) })

        XCTAssertEqual(byId[more]?.keepCurrentDelta, 5)
        XCTAssertEqual(byId[more]?.keepTotalDelta, 10)
        XCTAssertEqual(byId[fewer]?.canKeepLocalStars, false, "這台比較少：以家庭資料為準")
        XCTAssertEqual(byId[fewer]?.keepCurrentDelta, 0)
        XCTAssertEqual(byId[fewer]?.keepTotalDelta, 0)
        XCTAssertEqual(byId[totalOnly]?.canKeepLocalStars, false, "目前星星一樣、只有累積不同：不給保留")
        XCTAssertEqual(byId[totalOnly]?.keepTotalDelta, 0)
        XCTAssertEqual(byId[lowerTotal]?.keepCurrentDelta, 2)
        XCTAssertEqual(byId[lowerTotal]?.keepTotalDelta, 0, "累積比家庭資料少：不扣（等級不倒退）")
        XCTAssertTrue(report.hasKeepableStars)

        let none = scan(local: makeSnap(children: [child(fewer, "沛沛", stars: 30, total: 40, updatedAt: older)]),
                        canonical: makeSnap(children: [child(fewer, "沛沛", stars: 37, total: 50, updatedAt: older)]))
        XCTAssertFalse(none.hasKeepableStars)
    }

    /// 1.17.1 第二輪（A）：星星差異比的是「開始之後會顯示的值」（canonical ＋ 啟用後仍留在記錄上的自己事件），
    /// 不是 canonical。和它一樣的小孩不列（顯示不會變）；多出來的只算淨差額；比它少的照列（開始後會變多），不給保留。
    func testStarDiffIsNetOfEventsThatStayOnTheRecord() {
        let explained = UUID(), extra = UUID(), behind = UUID(), plain = UUID()
        let local = makeSnap(children: [child(explained, "小倢", stars: 42, total: 60, updatedAt: older),
                                        child(extra, "沛沛", stars: 45, total: 63, updatedAt: older),
                                        child(behind, "小寶", stars: 40, total: 53, updatedAt: older),
                                        child(plain, "阿弟", stars: 12, total: 20, updatedAt: older)])
        let canonical = makeSnap(children: [child(explained, "小倢", stars: 37, total: 50, updatedAt: older),
                                            child(extra, "沛沛", stars: 37, total: 50, updatedAt: older),
                                            child(behind, "小寶", stars: 37, total: 50, updatedAt: older),
                                            child(plain, "阿弟", stars: 10, total: 18, updatedAt: older)])
        let after = [explained: StarsValue(currentStars: 42, totalStarsEarned: 60),
                     extra: StarsValue(currentStars: 42, totalStarsEarned: 60),
                     behind: StarsValue(currentStars: 42, totalStarsEarned: 60)]

        let report = LegacyChangeScanner.scan(
            local: local, canonical: canonical,
            pendingSchedulerInstanceIds: LegacyChangeScanner.schedulerGeneratedInstanceIds(in: local),
            valuesAfterActivation: after, now: now)
        let byId = Dictionary(uniqueKeysWithValues: report.starDiffs.map { ($0.id, $0) })

        XCTAssertNil(byId[explained], "本機＝canonical ＋ 留著的事件：不列，也不提供保留（F10）")
        XCTAssertEqual(byId[extra]?.keepCurrentDelta, 3, "45 − 42，不是 45 − 37（F3）")
        XCTAssertEqual(byId[extra]?.keepTotalDelta, 3)
        XCTAssertEqual(byId[extra]?.afterStars, 42)
        XCTAssertEqual(byId[extra]?.canonicalStars, 37, "畫面上「家庭資料」那個數字照舊是 canonical")
        XCTAssertEqual(byId[behind]?.canKeepLocalStars, false, "比開始後的值少：不給保留")
        XCTAssertEqual(byId[behind]?.afterStars, 42, "照列，畫面寫開始後會變成 42")
        XCTAssertEqual(byId[plain]?.keepCurrentDelta, 2, "沒有留著的事件：照舊和 canonical 比")
        XCTAssertEqual(byId[plain]?.afterStars, 10)
    }

    // MARK: - §6.3 只在這台的小孩

    func testLocalOnlyChildIsItsOwnSectionAndItsSubtreeIsNotListed() {
        let localKid = UUID(), sharedKid = UUID()
        let assignmentId = UUID(), growthId = UUID(), redemptionId = UUID(), penaltyId = UUID()
        let local = makeSnap(
            children: [
                child(localKid, "小寶", updatedAt: newer,
                      assignments: [assignment(assignmentId, templateId: nil, title: "刷牙", updatedAt: newer)],
                      growth: [growth(growthId, height: 100, updatedAt: newer)]),
                child(sharedKid, "小倢", updatedAt: older),
            ],
            redemptions: [redemption(redemptionId, childId: localKid, updatedAt: newer)],
            penalties: [penalty(penaltyId, childId: localKid, updatedAt: newer)]
        )
        let canonical = makeSnap(children: [child(sharedKid, "小倢", updatedAt: older)])

        let report = scan(local: local, canonical: canonical)

        XCTAssertEqual(report.localOnlyChildren.map(\.title), ["小寶"])
        XCTAssertTrue(report.localOnly.isEmpty,
                      "他的指派／成長／兌換／約定跟著他留在這台，不是要移除的東西")
        // 清單裡只有小孩本身，kind＝profile（永久排除，整棵子樹不匯出）。
        let list = LegacyChangeScanner.discardList(from: report)
        XCTAssertEqual(list.entries.map(\.id), [localKid])
        XCTAssertEqual(list.entries.first?.kind, DiscardedEntry.Kind.profile)
        XCTAssertTrue(list.entries.first?.isPermanent ?? false)
    }

    /// 小孩本身改過名字＝全家共用的實體，照第 3 步退回 canonical。
    func testRenamedSharedChildIsAnEdit() {
        let kid = UUID()
        let local = makeSnap(children: [child(kid, "小倢", updatedAt: newer)])
        let canonical = makeSnap(children: [child(kid, "小捷", updatedAt: older)])

        let report = scan(local: local, canonical: canonical)

        XCTAssertEqual(report.locallyEdited.map(\.kind), [DiscardedEntry.Kind.profile])
        XCTAssertEqual(report.locallyEdited.first?.detail, "名字 小捷 → 小倢")
        XCTAssertTrue(report.localOnlyChildren.isEmpty)
    }

    // MARK: - 三種「不列入比對」

    /// 設計 §8.2 第 1 條：啟用當天小孩在這台完成的今日任務**必須**傳得回去。
    func testSchedulerGeneratedPendingInstancesAreNeverListed() {
        let assignmentId = UUID(), pendingId = UUID(), doneId = UUID()
        let local = makeSnap(instances: [
            inst(pendingId, assignment: assignmentId, "pending", updatedAt: newer),
            inst(doneId, assignment: assignmentId, "approved", points: 3,
                 submittedAt: newer, reviewedAt: newer, updatedAt: newer),
        ])
        let canonical = makeSnap()

        let ids = LegacyChangeScanner.schedulerGeneratedInstanceIds(in: local)
        XCTAssertEqual(ids, [pendingId])

        let report = LegacyChangeScanner.scan(local: local, canonical: canonical,
                                              pendingSchedulerInstanceIds: ids, now: now)
        XCTAssertEqual(report.localOnly.map(\.id), [doneId],
                       "沒被碰過的排程器實例不列入；已推進狀態的才算")
    }

    func testDerivedDataIsNotCompared() {
        let kid = UUID()
        let local = makeSnap(children: [child(kid, "小倢", updatedAt: older)],
                             achievements: [achievement(UUID(), childId: kid)])
        let canonical = makeSnap(children: [child(kid, "小倢", updatedAt: older)])

        let report = scan(local: local, canonical: canonical)

        XCTAssertTrue(report.isEmpty, "成就／連續天數是衍生資料，列出來只會嚇到家長")
    }

    func testTravelShareFieldsAreNotCompared() {
        let local = makeSnap(travelShareURL: "https://icloud.com/share/LOCAL",
                             travelShareUpdatedAt: newer, travelShareGeneration: 9,
                             travelOwnerRecordName: "_member_A")
        let canonical = makeSnap(travelShareURL: "https://icloud.com/share/CANON",
                                 travelShareUpdatedAt: older, travelShareGeneration: 1,
                                 travelOwnerRecordName: "_creator_A")

        XCTAssertTrue(scan(local: local, canonical: canonical).isEmpty)
    }

    // MARK: - 任務實例：以 (assignmentId, 日期) 對應

    func testAdvancedInstanceMatchesCanonicalBySlotNotOnlyById() {
        let assignmentId = UUID()
        // 同一個指派、同一天，兩台各自以新 UUID 產生——是同一筆，不是「只有這台有」。
        let local = makeSnap(instances: [
            inst(UUID(), assignment: assignmentId, "approved", points: 3,
                 submittedAt: newer, reviewedAt: newer, updatedAt: newer),
        ])
        let canonical = makeSnap(instances: [
            inst(UUID(), assignment: assignmentId, "pending", updatedAt: older),
        ])

        let report = scan(local: local, canonical: canonical)

        XCTAssertTrue(report.localOnly.isEmpty)
        XCTAssertEqual(report.locallyEdited.count, 1)
        XCTAssertEqual(report.locallyEdited.first?.detail, "待完成 → 已通過")
    }

    // MARK: - §6.4 第二台：用記錄上的清單過濾

    func testSecondDeviceFiltersWhatTheFirstOneAlreadyDiscarded() {
        let discardedId = UUID(), freshId = UUID()
        let local = makeSnap(templates: [template(discardedId, "收玩具", updatedAt: older),
                                         template(freshId, "澆花", updatedAt: newer)])
        let canonical = makeSnap()
        let onRecord = DiscardList(entries: [
            DiscardedEntry(id: discardedId, kind: DiscardedEntry.Kind.template, discardedVersion: older)
        ])

        let filtered = LegacyChangeScanner.filtered(scan(local: local, canonical: canonical), with: onRecord)

        XCTAssertEqual(filtered.localOnly.map(\.id), [freshId],
                       "第一台已經捨棄過的那一版不再問第二台")
    }

    /// F20：清單只擋「捨棄當下那一版」。捨棄之後家長又改過，就要再問一次。
    func testDiscardListIsNotAPermanentBlacklist() {
        let id = UUID()
        let local = makeSnap(templates: [template(id, "收玩具", updatedAt: newer)])
        let onRecord = DiscardList(entries: [
            DiscardedEntry(id: id, kind: DiscardedEntry.Kind.template, discardedVersion: older)
        ])

        let filtered = LegacyChangeScanner.filtered(scan(local: local, canonical: makeSnap()), with: onRecord)

        XCTAssertEqual(filtered.localOnly.map(\.id), [id],
                       "updatedAt 比 discardedVersion 新＝捨棄之後又改過，照常列出")
        XCTAssertFalse(onRecord.blocks(id: id, kind: DiscardedEntry.Kind.template, updatedAt: newer))
    }

    /// §6.3 的小孩例外：**不**套用放行規則，改得再新也不會重新出現。
    func testLocalOnlyChildStaysFilteredEvenAfterBeingEdited() {
        let kid = UUID()
        let local = makeSnap(children: [child(kid, "小寶", updatedAt: newer)])
        let onRecord = DiscardList(entries: [
            DiscardedEntry(id: kid, kind: DiscardedEntry.Kind.profile, discardedVersion: older)
        ])

        let filtered = LegacyChangeScanner.filtered(scan(local: local, canonical: makeSnap()), with: onRecord)

        XCTAssertTrue(filtered.localOnlyChildren.isEmpty,
                      "kind = profile 永久排除：放行一次就把整棵子樹送出去了")
    }

    // MARK: - 空報告

    func testIdenticalSnapshotsProduceAnEmptyReport() {
        let kid = UUID(), templateId = UUID()
        let snapshot = makeSnap(
            templates: [template(templateId, "刷牙", updatedAt: older)],
            children: [child(kid, "小倢", updatedAt: older)]
        )

        let report = scan(local: snapshot, canonical: snapshot)

        XCTAssertTrue(report.isEmpty)
        XCTAssertEqual(report.changeCount, 0)
    }

    /// 畫面標題的數字不含「只在這台的小孩」——那一區不會被移除。
    func testChangeCountExcludesLocalOnlyChildren() {
        let kid = UUID(), templateId = UUID()
        let local = makeSnap(templates: [template(templateId, "收玩具", updatedAt: newer)],
                             children: [child(kid, "小寶", updatedAt: newer)])

        let report = scan(local: local, canonical: makeSnap())

        XCTAssertEqual(report.changeCount, 1)
        XCTAssertEqual(report.localOnlyChildren.count, 1)
        XCTAssertFalse(report.isEmpty)
    }

    // MARK: - Fixtures（和 CanonicalWinsTests 同一套形狀）

    private func scan(local: FamilySnapshotData, canonical: FamilySnapshotData) -> LegacyChangeReport {
        LegacyChangeScanner.scan(
            local: local, canonical: canonical,
            pendingSchedulerInstanceIds: LegacyChangeScanner.schedulerGeneratedInstanceIds(in: local),
            now: now
        )
    }

    private func makeSnap(
        familyName: String = "測試家庭",
        levels: [FamilySnapshotData.LevelSnap] = [],
        templates: [FamilySnapshotData.TemplateSnap] = [],
        rewards: [FamilySnapshotData.RewardSnap] = [],
        children: [FamilySnapshotData.ChildSnap] = [],
        tombstones: [FamilySnapshotData.TombstoneSnap]? = nil,
        instances: [FamilySnapshotData.InstanceSnap]? = nil,
        redemptions: [FamilySnapshotData.RedemptionSnap]? = nil,
        achievements: [FamilySnapshotData.AchievementSnap]? = nil,
        penalties: [FamilySnapshotData.PenaltySnap]? = nil,
        travelShareURL: String? = nil,
        travelShareUpdatedAt: Date? = nil,
        travelShareGeneration: Int? = nil,
        travelOwnerRecordName: String? = nil
    ) -> FamilySnapshotData {
        FamilySnapshotData(
            version: 4, exportedAt: now, familyName: familyName,
            levelDefinitions: levels, taskTemplates: templates, rewards: rewards,
            children: children, tombstones: tombstones, instances: instances,
            redemptions: redemptions, achievements: achievements, penalties: penalties,
            penaltyCapEnabled: nil, penaltyCap: nil, penaltySettingsUpdatedAt: nil,
            travelShareURL: travelShareURL, travelShareUpdatedAt: travelShareUpdatedAt,
            travelShareGeneration: travelShareGeneration,
            travelOwnerRecordName: travelOwnerRecordName
        )
    }

    private func template(_ id: UUID, _ title: String, updatedAt: Date?) -> FamilySnapshotData.TemplateSnap {
        .init(id: id, title: title, taskDescription: nil, iconName: "circle",
              category: "chores", difficulty: "easy", pointValue: 1,
              requiresProof: false, sortOrder: 0, updatedAt: updatedAt)
    }

    private func reward(_ id: UUID, _ title: String, updatedAt: Date?) -> FamilySnapshotData.RewardSnap {
        .init(id: id, title: title, iconName: "gift", cost: 10, tier: "small",
              rewardDescription: nil, sortOrder: 0, updatedAt: updatedAt)
    }

    private func child(
        _ id: UUID, _ name: String, stars: Int = 3, total: Int = 10,
        updatedAt: Date?, assignments: [FamilySnapshotData.AssignmentSnap] = [],
        growth: [FamilySnapshotData.GrowthSnap]? = nil
    ) -> FamilySnapshotData.ChildSnap {
        .init(id: id, name: name, avatarName: "figure.child", currentStars: stars,
              totalStarsEarned: total, currentStreak: 0, longestStreak: 0,
              assignments: assignments, updatedAt: updatedAt, streakUpdatedAt: nil,
              starsUpdatedAt: nil, lastCompletedDate: nil,
              lastDailyBonusDate: nil, lastDailyBonusAmount: nil, bonusHistory: nil,
              birthDate: nil, gender: nil, growthRecords: growth)
    }

    private func assignment(_ id: UUID, templateId: UUID?, title: String,
                            updatedAt: Date?, isActive: Bool = true) -> FamilySnapshotData.AssignmentSnap {
        .init(id: id, templateId: templateId, templateTitle: title,
              recurrenceRule: "daily", isActive: isActive, updatedAt: updatedAt)
    }

    private func growth(_ id: UUID, height: Double, updatedAt: Date?) -> FamilySnapshotData.GrowthSnap {
        .init(id: id, date: now, heightCm: height, weightKg: nil, note: nil, updatedAt: updatedAt)
    }

    private func inst(_ id: UUID, assignment: UUID?, _ status: String, points: Int = 0,
                      submittedAt: Date? = nil, reviewedAt: Date? = nil,
                      updatedAt: Date?) -> FamilySnapshotData.InstanceSnap {
        .init(id: id, assignmentId: assignment, date: now, status: status,
              pointsAwarded: points, submittedAt: submittedAt, reviewedAt: reviewedAt,
              updatedAt: updatedAt)
    }

    private func redemption(_ id: UUID, childId: UUID?, updatedAt: Date?) -> FamilySnapshotData.RedemptionSnap {
        .init(id: id, childId: childId, rewardId: nil, rewardTitle: "冰淇淋",
              pointsSpent: 10, status: "requested", requestedAt: older,
              decidedAt: nil, updatedAt: updatedAt)
    }

    private func penalty(_ id: UUID, childId: UUID?, updatedAt: Date?) -> FamilySnapshotData.PenaltySnap {
        .init(id: id, childId: childId, reason: "沒收拾玩具", stars: 2, redeemedStars: 0,
              makeupInstanceId: nil, makeupTitle: nil, status: "active",
              createdAt: older, updatedAt: updatedAt)
    }

    private func achievement(_ id: UUID, childId: UUID?) -> FamilySnapshotData.AchievementSnap {
        .init(id: id, childId: childId, badgeId: "first_star", earnedAt: older)
    }

    private func tomb(_ id: UUID, _ kind: Tombstone.Kind, at date: Date) -> FamilySnapshotData.TombstoneSnap {
        .init(id: id, kind: kind.rawValue, deletedAt: date)
    }
}
