import SwiftData
import XCTest
@testable import KidHabitTracker

/// 1.17 第 6a 個 PR：`MemberMergeGate` 的九道關卡
/// （規格 §3.2 步驟 4、§4.3–§4.8、§9 的 F1／F2／F6／F7／F10／F12／F15／F17；SYNC_PR6A_DESIGN.md §4）。
///
/// 每一道關卡都有「通過」與「擋下」兩種情境，而且每一道都釘住**失效方向**：
///
/// | 關卡 | 擋下時事件怎麼辦 | 為什麼 |
/// |---|---|---|
/// | (a) 身分／名單 | **丟掉** | 身分不對的記錄整筆忽略（F10）；pending 的還沒被家長核准 |
/// | (b) schemaV | **丟掉** | 看不懂的版本寫出來的事件，欄位語意可能不一樣 |
/// | (c) epoch | 照常收 | 過濾由 `StarEventLedger` 做，關卡不自己篩（F1／F17） |
/// | (d) 60 天 | 照常收 | 規格明寫「`starEventsJSON` 不受這條時效影響」（F2） |
/// | (e)(f)(g)(h) | 照常收 | 這四道只改快照的內容，不影響事件 |
/// | (i) 重入 | 整輪停手 | 代碼換了／家庭沒了就什麼都不要寫（F15） |
///
/// 除了 `testChainLandsInTheStoreThroughMergeRemoteChain`（in-memory store，驗疊合鏈真的只 apply 一次）
/// 之外全部是純值運算：沒有 gateway、沒有 SwiftData、沒有 UserDefaults。
final class MemberMergeGateTests: XCTestCase {

    // MARK: - 固定值

    private let code = "TESTCODE01"
    /// 建立者自己的 userRecordName。
    private let me = "_creator_A"
    private let m1 = "_m1"
    private let m2 = "_m2"
    private let epoch = "ep-1"
    /// 整秒起算：線上格式是 ISO8601，只到秒。
    private let t0 = Date(timeIntervalSince1970: 1_790_000_000)

    private func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }
    private func days(_ count: Double) -> TimeInterval { count * 86_400 }

    private func childId(_ seed: String) -> UUID {
        let bytes = Array(seed.utf8.prefix(16)) + Array(repeating: UInt8(0), count: 16)
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    private var knownChild: UUID { childId("known") }
    private var memberChild: UUID { childId("member-made") }

    // MARK: - 建構工具

    private func child(_ id: UUID,
                       name: String = "小倢",
                       current: Int = 0,
                       total: Int = 0,
                       clock: Date? = nil,
                       semantic: Date? = nil,
                       assignments: [FamilySnapshotData.AssignmentSnap] = [],
                       growth: [FamilySnapshotData.GrowthSnap]? = nil) -> FamilySnapshotData.ChildSnap {
        FamilySnapshotData.ChildSnap(
            id: id, name: name, avatarName: "bear",
            currentStars: current, totalStarsEarned: total,
            currentStreak: 1, longestStreak: 2, assignments: assignments,
            updatedAt: clock, streakUpdatedAt: clock, starsUpdatedAt: clock,
            lastCompletedDate: semantic, lastDailyBonusDate: semantic, lastDailyBonusAmount: 2,
            bonusHistory: nil, birthDate: semantic, gender: "female", growthRecords: growth
        )
    }

    private func snapshot(version: Int = 4,
                          familyName: String = "成員家庭",
                          children: [FamilySnapshotData.ChildSnap] = [],
                          tombstones: [FamilySnapshotData.TombstoneSnap]? = nil,
                          instances: [FamilySnapshotData.InstanceSnap]? = nil,
                          redemptions: [FamilySnapshotData.RedemptionSnap]? = nil,
                          achievements: [FamilySnapshotData.AchievementSnap]? = nil,
                          penalties: [FamilySnapshotData.PenaltySnap]? = nil,
                          levels: [FamilySnapshotData.LevelSnap] = [],
                          templates: [FamilySnapshotData.TemplateSnap] = [],
                          rewards: [FamilySnapshotData.RewardSnap] = [],
                          exportedAt: Date? = nil,
                          penaltySettingsUpdatedAt: Date? = nil,
                          travel: Bool = false) -> FamilySnapshotData {
        FamilySnapshotData(
            version: version, exportedAt: exportedAt ?? t0, familyName: familyName,
            levelDefinitions: levels, taskTemplates: templates, rewards: rewards, children: children,
            tombstones: tombstones, instances: instances, redemptions: redemptions,
            achievements: achievements, penalties: penalties,
            penaltyCapEnabled: true, penaltyCap: 5,
            penaltySettingsUpdatedAt: penaltySettingsUpdatedAt,
            travelShareURL: travel ? "https://www.icloud.com/share/FAKE" : nil,
            travelShareUpdatedAt: travel ? t0 : nil,
            travelShareGeneration: travel ? 9 : nil,
            travelOwnerRecordName: travel ? m1 : nil
        )
    }

    private func record(memberId: String? = nil,
                        creator: String? = nil,
                        recordName: String? = nil,
                        familyCode: String? = nil,
                        modifiedAt: Date? = nil,
                        tag: String? = "tag-1",
                        schemaV: Int64? = 1,
                        recordEpoch: String? = nil,
                        state: String? = MemberRecordState.active,
                        label: String? = "媽媽的 iPhone",
                        snapshot content: FamilySnapshotData? = nil,
                        events: [StarEvent] = []) throws -> MemberRecordDTO {
        let id = memberId ?? m1
        var dto = MemberRecordDTO(recordName: recordName ?? "family-\(code)-m-\(id)")
        dto.creatorUserRecordName = creator ?? id
        dto.memberId = id
        dto.familyCode = familyCode ?? code
        dto.state = state
        dto.label = label
        dto.schemaV = schemaV
        dto.epoch = recordEpoch ?? epoch
        dto.modificationDate = modifiedAt ?? t0
        dto.recordChangeTag = tag
        dto.updatedAt = modifiedAt ?? t0
        if let content {
            dto.dataJSON = try MemberSnapshotCodec.payload(content)
            dto.contentHash = try MemberSnapshotCodec.contentHash(content)
        }
        if !events.isEmpty {
            dto.starEventsJSON = StarEvent.encodeList(events, encoder: MemberRecordCoder.encoder)
        }
        return dto
    }

    private func roster(_ status: String = MemberRosterStatus.active,
                        memberId: String? = nil,
                        absorbedTag: String? = nil,
                        extra: [FamilyRosterPayload.Member] = []) -> FamilyRoster {
        let id = memberId ?? m1
        let member = FamilyRosterPayload.Member(memberId: id,
                                                recordName: "family-\(code)-m-\(id)",
                                                status: status,
                                                firstSeenAt: t0,
                                                absorbedTag: absorbedTag,
                                                lastSeenAt: t0)
        return FamilyRoster(FamilyRosterPayload(members: [member] + extra))
    }

    private func rosterMember(_ id: String, status: String = MemberRosterStatus.active,
                              absorbedTag: String? = nil) -> FamilyRosterPayload.Member {
        FamilyRosterPayload.Member(memberId: id, recordName: "family-\(code)-m-\(id)",
                                   status: status, firstSeenAt: t0,
                                   absorbedTag: absorbedTag, lastSeenAt: t0)
    }

    private func context(me who: String?? = nil,
                         epoch which: String? = nil,
                         now: Date? = nil,
                         thisSchemaV: Int64 = 1,
                         localStars: [UUID: StarsValue] = [:],
                         canonicalTombstones: Set<MemberMergeGate.TombstoneKey> = []) -> MemberMergeGate.Context {
        MemberMergeGate.Context(code: code,
                                me: who ?? me,
                                epoch: which ?? epoch,
                                now: now ?? at(60),
                                thisSchemaV: thisSchemaV,
                                localStars: localStars,
                                canonicalTombstones: canonicalTombstones)
    }

    /// 走完整條路：3a 的跳過判定 → 解碼 → 九道關卡的 (a)–(h)。
    private func verdict(_ dto: MemberRecordDTO,
                         roster: FamilyRoster,
                         context ctx: MemberMergeGate.Context) -> MemberMergeGate.Verdict {
        let policy = MemberMergeGate.decodePolicy(for: dto, roster: roster)
        return MemberMergeGate.evaluate(MemberMergeGate.decode(dto, policy: policy), roster: roster, in: ctx)
    }

    private func serverBaseline(_ snapshot: FamilySnapshotData) throws -> ServerBaseline {
        var record = FamilyRecordDTO(recordName: "family-\(code)")
        record.dataJSON = try JSONEncoder.snapshotEncoder.encode(snapshot)
        return try XCTUnwrap(ServerBaseline(serverRecord: record))
    }

    private func event(_ src: String, child: UUID, delta: Int = 3,
                       ep: String? = nil, by: String? = nil) -> StarEvent {
        StarEvent(id: StarEventLedger.eventId(src: src), src: src, child: child,
                  at: t0, ep: ep ?? epoch, by: by ?? m1, dCur: delta, dTot: delta)
    }

    // MARK: - (a) 身分三者一致 ＋ 名單 status

    /// 通過：三者一致、名單 active → 合併。
    /// 1.17.1 第二輪 L5：成員快照有、canonical 沒有的刪除標記筆數（以 (id, kind) 計；同一筆的時間不同不重算）。
    func testUnmergedDeletionCountIsMemberTombstonesMinusCanonical() {
        let shared = FamilySnapshotData.TombstoneSnap(id: childId("shared"), kind: "template", deletedAt: t0)
        let mine = FamilySnapshotData.TombstoneSnap(id: childId("mine"), kind: "reward", deletedAt: t0)
        let mineToo = FamilySnapshotData.TombstoneSnap(id: childId("mine2"), kind: "assignment", deletedAt: t0)
        let sharedLater = FamilySnapshotData.TombstoneSnap(id: childId("shared"), kind: "template", deletedAt: at(60))
        let member = snapshot(tombstones: [sharedLater, mine, mineToo])
        XCTAssertEqual(MemberMergeGate.unmergedDeletionCount(member: member, canonical: snapshot(tombstones: [shared])), 2)
        XCTAssertEqual(MemberMergeGate.unmergedDeletionCount(member: member, canonical: nil), 3)
        XCTAssertEqual(MemberMergeGate.unmergedDeletionCount(member: snapshot(), canonical: snapshot(tombstones: [shared])), 0)
    }

    func testIdentityConsistentActiveMemberMerges() throws {
        let dto = try record(snapshot: snapshot(children: [child(knownChild)]),
                             events: [event("asg:a:award", child: knownChild)])
        let verdict = verdict(dto, roster: roster(), context: context())

        XCTAssertTrue(verdict.isMerge)
        XCTAssertEqual(verdict.merged?.memberId, m1)
        XCTAssertEqual(verdict.events.count, 1)
    }

    /// 擋下：`creatorUserRecordName != memberId`（有人用別人的名字建記錄，F10）→ **整筆忽略，事件也丟**。
    func testIdentityMismatchDropsTheWholeRecordIncludingEvents() throws {
        let dto = try record(creator: "_someone_else",
                             snapshot: snapshot(children: [child(knownChild)]),
                             events: [event("asg:a:award", child: knownChild)])
        let verdict = verdict(dto, roster: roster(), context: context())

        XCTAssertEqual(verdict.skipReason, .identityMismatch("creator-vs-memberid"))
        XCTAssertTrue(verdict.events.isEmpty)
    }

    /// 擋下：memberId 和 recordName 對不上（搶名之後改寫欄位）。
    func testMemberIdMustMatchTheRecordName() throws {
        let dto = try record(recordName: "family-\(code)-m-_someone_else",
                             snapshot: snapshot(children: [child(knownChild)]))
        XCTAssertEqual(verdict(dto, roster: roster(), context: context()).skipReason,
                       .identityMismatch("memberid-vs-name"))
    }

    /// 擋下：`__defaultOwner__` 只會被解析成**這台自己**，所以別人寫 `__defaultOwner__` 冒充不了。
    func testDefaultOwnerCannotBeUsedToImpersonateAnotherMember() throws {
        let dto = try record(creator: "__defaultOwner__",
                             snapshot: snapshot(children: [child(knownChild)]))
        XCTAssertEqual(verdict(dto, roster: roster(), context: context()).skipReason,
                       .identityMismatch("creator-vs-memberid"))
    }

    /// 擋下：拿不到這台的 userRecordName → fail-closed，誰都不合併。
    func testUnknownSelfSkipsEveryone() throws {
        let dto = try record(snapshot: snapshot(children: [child(knownChild)]),
                             events: [event("asg:a:award", child: knownChild)])
        let verdict = verdict(dto, roster: roster(), context: context(me: .some(nil)))

        XCTAssertEqual(verdict.skipReason, .identityUnknown)
        XCTAssertTrue(verdict.events.isEmpty)
    }

    /// 擋下：名單上是 pending（還沒核准）→ 只記「最後出現時間」，**不合併、不收事件**。
    func testPendingMemberIsOnlySightedNeverMerged() throws {
        let dto = try record(snapshot: snapshot(children: [child(knownChild)]),
                             events: [event("asg:a:award", child: knownChild)])
        let verdict = verdict(dto, roster: roster(MemberRosterStatus.pending), context: context())

        XCTAssertEqual(verdict.skipReason, .pendingApproval)
        XCTAssertTrue(verdict.events.isEmpty)
        XCTAssertEqual(verdict.skipReason?.countsAsSighting, true)
    }

    /// 擋下：已被移除 → 名單一格都不動（`countsAsSighting == false`）。
    func testRemovedMemberTouchesNothing() throws {
        let dto = try record(snapshot: snapshot(children: [child(knownChild)]),
                             events: [event("asg:a:award", child: knownChild)])
        let verdict = verdict(dto, roster: roster(MemberRosterStatus.removed), context: context())

        XCTAssertEqual(verdict.skipReason, .removed)
        XCTAssertTrue(verdict.events.isEmpty)
        XCTAssertEqual(verdict.skipReason?.countsAsSighting, false)

        let plan = MemberMergeGate.fold([MemberMergeGate.Evaluation(
            memberId: m1, recordName: dto.recordName, recordChangeTag: dto.recordChangeTag,
            modificationDate: dto.modificationDate, label: dto.label, issues: [], verdict: verdict)],
                                        canonical: nil, mayStillMerge: { true })
        XCTAssertTrue(plan.sighted.isEmpty)
        XCTAssertTrue(plan.absorbed.isEmpty)
    }

    /// 擋下：名單上根本沒有這個 memberId（發現查詢還沒把他加進來）。
    func testMemberMissingFromTheRosterIsSkipped() throws {
        let dto = try record(snapshot: snapshot(children: [child(knownChild)]))
        let other = FamilyRoster(FamilyRosterPayload(members: [rosterMember(m2)]))
        XCTAssertEqual(verdict(dto, roster: other, context: context()).skipReason, .notInRoster)
    }

    /// 擋下：`familyCode` 欄位指到別的家庭。
    func testForeignFamilyCodeIsIgnored() throws {
        let dto = try record(familyCode: "OTHERCODE1",
                             snapshot: snapshot(children: [child(knownChild)]))
        XCTAssertEqual(verdict(dto, roster: roster(), context: context()).skipReason,
                       .identityMismatch("family-code"))
    }

    // MARK: - (b) schemaV／isFromNewerApp

    /// 擋下：記錄的 `schemaV` 比這台新 → **只略過這一位**，事件也不收。
    func testNewerSchemaVersionSkipsThisMemberOnly() throws {
        let newer = try record(memberId: m1, schemaV: 2,
                               snapshot: snapshot(children: [child(knownChild)]),
                               events: [event("asg:a:award", child: knownChild)])
        let older = try record(memberId: m2, modifiedAt: at(10), tag: "tag-2", schemaV: 1,
                               snapshot: snapshot(familyName: "第二位", children: [child(knownChild)]),
                               events: [event("asg:b:award", child: knownChild)])
        let both = FamilyRoster(FamilyRosterPayload(members: [rosterMember(m1), rosterMember(m2)]))
        let ctx = context()

        let blocked = verdict(newer, roster: both, context: ctx)
        XCTAssertEqual(blocked.skipReason, .needsUpgrade)
        XCTAssertTrue(blocked.events.isEmpty)
        XCTAssertTrue(verdict(older, roster: both, context: ctx).isMerge)
    }

    /// 通過：`schemaV` 和這台相同。
    func testSameSchemaVersionPasses() throws {
        let dto = try record(schemaV: 1, snapshot: snapshot(children: [child(knownChild)]))
        XCTAssertTrue(verdict(dto, roster: roster(), context: context()).isMerge)
    }

    /// 擋下：dataJSON 是更新版本的 App 寫的 → **不解碼、不合併**（synthesized Codable 會靜默丟欄位）。
    func testSnapshotFromANewerAppIsNeitherDecodedNorMerged() throws {
        let dto = try record(snapshot: snapshot(version: FamilySnapshotData.currentVersion + 1,
                                                children: [child(knownChild)]))
        let prepared = MemberMergeGate.decode(dto, policy: .full)

        XCTAssertNil(prepared.snapshot, "版本比這台新時不可以解碼")
        XCTAssertEqual(prepared.snapshotVersion, FamilySnapshotData.currentVersion + 1)
        XCTAssertEqual(MemberMergeGate.evaluate(prepared, roster: roster(), in: context()).skipReason,
                       .needsUpgrade)
    }

    // MARK: - (c) epoch（§4.6、F17）

    /// 通過：epoch 不同時**內容照常合併**，只是記一筆「舊世代」。
    func testOldGenerationStillMergesContent() throws {
        let dto = try record(recordEpoch: "ep-0",
                             snapshot: snapshot(children: [child(knownChild)]),
                             events: [event("asg:a:award", child: knownChild, ep: "ep-0")])
        let verdict = verdict(dto, roster: roster(), context: context())

        XCTAssertTrue(verdict.isMerge)
        XCTAssertEqual(verdict.merged?.generationMatches, false)
        XCTAssertEqual(verdict.events.count, 1, "關卡不篩事件，過濾一律由 ledger 做")
    }

    /// 舊世代事件的結局：`StarEventLedger.apply` 把它丟進 `needsConfirmation`，星星不動（F17）。
    func testOldGenerationEventsEndUpWaitingForConfirmation() throws {
        let dto = try record(recordEpoch: "ep-0",
                             snapshot: snapshot(children: [child(knownChild)]),
                             events: [event("asg:a:award", child: knownChild, delta: 7, ep: "ep-0")])
        let plan = MemberMergeGate.fold([evaluation(dto, roster: roster(), context: context())],
                                        canonical: nil, mayStillMerge: { true })
        XCTAssertEqual(plan.oldGenerationMemberIds, [m1])

        let base = try serverBaseline(snapshot(children: [child(knownChild, current: 10, total: 20)]))
        let result = StarEventLedger.apply(StarApplyInput(base: base,
                                                          candidates: plan.candidates,
                                                          epoch: epoch,
                                                          now: at(60),
                                                          knownChildIds: [knownChild]))
        XCTAssertEqual(result.needsConfirmation.count, 1)
        XCTAssertEqual(result.values[knownChild]?.currentStars, 10)
    }

    /// 對照組：epoch 相同的同一筆事件會被套用。
    func testCurrentGenerationEventsAreApplied() throws {
        let dto = try record(snapshot: snapshot(children: [child(knownChild)]),
                             events: [event("asg:a:award", child: knownChild, delta: 7)])
        let plan = MemberMergeGate.fold([evaluation(dto, roster: roster(), context: context())],
                                        canonical: nil, mayStillMerge: { true })
        let base = try serverBaseline(snapshot(children: [child(knownChild, current: 10, total: 20)]))
        let result = StarEventLedger.apply(StarApplyInput(base: base,
                                                          candidates: plan.candidates,
                                                          epoch: epoch,
                                                          now: at(60),
                                                          knownChildIds: [knownChild]))
        XCTAssertTrue(result.needsConfirmation.isEmpty)
        XCTAssertEqual(result.values[knownChild]?.currentStars, 17)
        XCTAssertEqual(result.appliedOrder.count, 1)
    }

    // MARK: - (d) 60 天時效（F7／F2）

    /// 擋下：超過 60 天的 `dataJSON` 不合併（不讓已刪資料復活），**但事件照常收**。
    func testContentOlderThanSixtyDaysIsSkippedWhileEventsSurvive() throws {
        let old = at(-days(61))
        let dto = try record(modifiedAt: old,
                             snapshot: snapshot(children: [child(knownChild)]),
                             events: [event("asg:a:award", child: knownChild)])
        let verdict = verdict(dto, roster: roster(), context: context(now: t0))

        XCTAssertEqual(verdict.skipReason, .staleContent)
        XCTAssertEqual(verdict.events.count, 1, "規格明寫 starEventsJSON 不受時效影響")
        XCTAssertEqual(verdict.events.first?.serverSeenAt, old, "年齡一律以伺服器時間為準（§4.4 I3）")
    }

    /// 通過：差一天就到期的記錄照常合併。
    func testContentJustUnderSixtyDaysStillMerges() throws {
        let dto = try record(modifiedAt: at(-days(59)),
                             snapshot: snapshot(children: [child(knownChild)]))
        XCTAssertTrue(verdict(dto, roster: roster(), context: context(now: t0)).isMerge)
    }

    // MARK: - (e) 時鐘夾限（F6）

    /// 所有「時鐘」欄位都要被夾到 `modificationDate ＋ 5 分鐘`。
    ///
    /// 兩段證據：逐欄比對，加上**整份 JSON 掃描**——未來 schema 多一個時鐘欄位而忘了夾，
    /// 掃描這一段就會紅。
    func testEveryClockFieldIsClampedToModificationDatePlusFiveMinutes() throws {
        let modified = t0
        let limit = modified.addingTimeInterval(MemberMergeGate.clockSkewAllowance)
        let fastClock = limit.addingTimeInterval(days(365))        // 時鐘調快一年的成員裝置
        let semantic = limit.addingTimeInterval(days(730))         // 語意日期（不可以被夾）

        let content = snapshot(
            children: [child(knownChild, clock: fastClock, semantic: semantic,
                             assignments: [FamilySnapshotData.AssignmentSnap(
                                id: childId("asg"), templateId: childId("tpl"), templateTitle: "刷牙",
                                recurrenceRule: "daily", isActive: true, updatedAt: fastClock)],
                             growth: [FamilySnapshotData.GrowthSnap(
                                id: childId("growth"), date: semantic, heightCm: 120, weightKg: 24,
                                note: nil, updatedAt: fastClock)])],
            tombstones: [FamilySnapshotData.TombstoneSnap(id: childId("tomb"), kind: "template",
                                                          deletedAt: fastClock)],
            instances: [FamilySnapshotData.InstanceSnap(
                id: childId("inst"), assignmentId: childId("asg"), date: semantic, status: "approved",
                pointsAwarded: 2, submittedAt: fastClock, reviewedAt: fastClock, updatedAt: fastClock)],
            redemptions: [FamilySnapshotData.RedemptionSnap(
                id: childId("rdm"), childId: knownChild, rewardId: childId("rwd"), rewardTitle: "冰淇淋",
                pointsSpent: 5, status: "approved", requestedAt: fastClock, decidedAt: fastClock,
                updatedAt: fastClock)],
            achievements: [FamilySnapshotData.AchievementSnap(
                id: childId("ach"), childId: knownChild, badgeId: "first", earnedAt: fastClock)],
            penalties: [FamilySnapshotData.PenaltySnap(
                id: childId("pen"), childId: knownChild, reason: "約定", stars: 2, redeemedStars: 0,
                makeupInstanceId: nil, makeupTitle: nil, status: "active",
                createdAt: fastClock, updatedAt: fastClock)],
            levels: [FamilySnapshotData.LevelSnap(id: childId("lvl"), order: 1, name: "新手",
                                                  requiredStars: 0, iconName: "star", updatedAt: fastClock)],
            templates: [FamilySnapshotData.TemplateSnap(
                id: childId("tpl"), title: "刷牙", taskDescription: nil, iconName: "star",
                category: "daily", difficulty: "easy", pointValue: 2, requiresProof: false,
                sortOrder: 0, updatedAt: fastClock)],
            rewards: [FamilySnapshotData.RewardSnap(
                id: childId("rwd"), title: "冰淇淋", iconName: "gift", cost: 5, tier: "small",
                rewardDescription: nil, sortOrder: 0, updatedAt: fastClock)],
            exportedAt: fastClock,
            penaltySettingsUpdatedAt: fastClock)

        let dto = try record(modifiedAt: modified, snapshot: content)
        let merged = try XCTUnwrap(verdict(dto, roster: roster(),
                                           context: context(now: at(120),
                                                            localStars: [knownChild: StarsValue(currentStars: 0,
                                                                                                totalStarsEarned: 0)]))
            .mergedSnapshot)

        XCTAssertEqual(merged.exportedAt, limit)
        XCTAssertEqual(merged.penaltySettingsUpdatedAt, limit)
        XCTAssertEqual(merged.levelDefinitions.first?.updatedAt, limit)
        XCTAssertEqual(merged.taskTemplates.first?.updatedAt, limit)
        XCTAssertEqual(merged.rewards.first?.updatedAt, limit)
        let mergedChild = try XCTUnwrap(merged.children.first)
        XCTAssertEqual(mergedChild.updatedAt, limit)
        XCTAssertEqual(mergedChild.streakUpdatedAt, limit)
        XCTAssertEqual(mergedChild.assignments.first?.updatedAt, limit)
        XCTAssertEqual(mergedChild.growthRecords?.first?.updatedAt, limit)
        XCTAssertEqual(merged.tombstones?.first?.deletedAt, limit)
        let instance = try XCTUnwrap(merged.instances?.first)
        XCTAssertEqual(instance.submittedAt, limit)
        XCTAssertEqual(instance.reviewedAt, limit)
        XCTAssertEqual(instance.updatedAt, limit)
        let redemption = try XCTUnwrap(merged.redemptions?.first)
        XCTAssertEqual(redemption.requestedAt, limit)
        XCTAssertEqual(redemption.decidedAt, limit)
        XCTAssertEqual(redemption.updatedAt, limit)
        XCTAssertEqual(merged.achievements?.first?.earnedAt, limit)
        XCTAssertEqual(merged.penalties?.first?.createdAt, limit)
        XCTAssertEqual(merged.penalties?.first?.updatedAt, limit)
        // `starsUpdatedAt` 走 (g)，比夾限更嚴（`.distantPast`），一併確認它沒有留在未來。
        XCTAssertEqual(mergedChild.starsUpdatedAt, .distantPast)

        // 整份掃描：夾限之前那個「一年後」的時間字串一個都不能留下來。
        let formatter = ISO8601DateFormatter()
        let fastMark = formatter.string(from: fastClock)
        let before = try String(decoding: MemberSnapshotCodec.payload(content), as: UTF8.self)
        let after = try String(decoding: MemberSnapshotCodec.payload(merged), as: UTF8.self)
        XCTAssertTrue(before.contains(fastMark), "對照組：夾限之前這個時間字串一定在（不然掃描沒有意義）")
        XCTAssertFalse(after.contains(fastMark), "有時鐘欄位沒被夾——schema 新增欄位時要補進 rebuilt")
    }

    /// 語意日期不可以被夾：夾它們等於竄改資料本身。
    func testSemanticDatesAreNeverClamped() throws {
        let limit = t0.addingTimeInterval(MemberMergeGate.clockSkewAllowance)
        let semantic = limit.addingTimeInterval(days(730))
        let content = snapshot(
            children: [child(knownChild, clock: limit.addingTimeInterval(days(365)), semantic: semantic,
                             growth: [FamilySnapshotData.GrowthSnap(id: childId("growth"), date: semantic,
                                                                    heightCm: 120, weightKg: 24, note: nil,
                                                                    updatedAt: limit.addingTimeInterval(days(365)))])],
            instances: [FamilySnapshotData.InstanceSnap(
                id: childId("inst"), assignmentId: childId("asg"), date: semantic, status: "pending",
                pointsAwarded: 0, submittedAt: nil, reviewedAt: nil, updatedAt: nil)])

        let dto = try record(snapshot: content)
        let merged = try XCTUnwrap(verdict(dto, roster: roster(), context: context()).mergedSnapshot)
        let mergedChild = try XCTUnwrap(merged.children.first)

        XCTAssertEqual(mergedChild.birthDate, semantic)
        XCTAssertEqual(mergedChild.lastCompletedDate, semantic)
        XCTAssertEqual(mergedChild.lastDailyBonusDate, semantic)
        XCTAssertEqual(mergedChild.growthRecords?.first?.date, semantic)
        XCTAssertEqual(merged.instances?.first?.date, semantic)
    }

    // MARK: - (f) 旅行四欄（F12）

    /// 擋下：成員記錄帶著旅行四欄也搶不走 owner——寫入端剝一次，合併端再剝一次。
    func testTravelShareFieldsAreStrippedAgain() throws {
        let dto = try record(snapshot: snapshot(children: [child(knownChild)], travel: true))
        let merged = try XCTUnwrap(verdict(dto, roster: roster(), context: context()).mergedSnapshot)

        XCTAssertNil(merged.travelShareURL)
        XCTAssertNil(merged.travelShareUpdatedAt)
        XCTAssertNil(merged.travelShareGeneration)
        XCTAssertNil(merged.travelOwnerRecordName)
    }

    // MARK: - (g) 星星群組中和（F1）

    /// 建立者本機有這個小孩 → 換成**建立者本機的值**，時鐘 `.distantPast`。
    func testKnownChildKeepsTheCreatorsOwnStars() throws {
        let dto = try record(snapshot: snapshot(children: [child(knownChild, current: 999, total: 999,
                                                                 clock: t0)]))
        let local = [knownChild: StarsValue(currentStars: 50, totalStarsEarned: 120,
                                            starsUpdatedAt: at(-days(30)))]
        let merged = try XCTUnwrap(verdict(dto, roster: roster(),
                                           context: context(localStars: local)).mergedSnapshot)
        let mergedChild = try XCTUnwrap(merged.children.first)

        XCTAssertEqual(mergedChild.currentStars, 50)
        XCTAssertEqual(mergedChild.totalStarsEarned, 120)
        XCTAssertEqual(mergedChild.starsUpdatedAt, .distantPast,
                       "寫 nil 會退回成員的 updatedAt（幾分鐘前）而贏過本機，全家星星會歸零或倒退")
    }

    /// 成員新建的小孩 → 0／0，星星全部由事件決定。
    func testChildCreatedByAMemberStartsFromZero() throws {
        let dto = try record(snapshot: snapshot(children: [child(memberChild, name: "沛沛",
                                                                 current: 42, total: 88, clock: t0)]))
        let merged = try XCTUnwrap(verdict(dto, roster: roster(),
                                           context: context(localStars: [knownChild: StarsValue(currentStars: 5,
                                                                                                totalStarsEarned: 5)]))
            .mergedSnapshot)
        let mergedChild = try XCTUnwrap(merged.children.first)

        XCTAssertEqual(mergedChild.id, memberChild)
        XCTAssertEqual(mergedChild.currentStars, 0)
        XCTAssertEqual(mergedChild.totalStarsEarned, 0)
        XCTAssertEqual(mergedChild.starsUpdatedAt, .distantPast)
        XCTAssertEqual(mergedChild.name, "沛沛", "只有星星群組被中和，其他欄位照常合併")
    }

    /// `PendingChildDeletions` 裡的小孩也算「建立者本機有」——不可以被當成新小孩歸零。
    func testChildPendingDeletionKeepsItsStars() throws {
        let dto = try record(snapshot: snapshot(children: [child(knownChild, current: 999, total: 999)]))
        let local = [knownChild: StarsValue(currentStars: 7, totalStarsEarned: 9)]
        let merged = try XCTUnwrap(verdict(dto, roster: roster(),
                                           context: context(localStars: local)).mergedSnapshot)

        XCTAssertEqual(merged.children.first?.currentStars, 7)
    }

    /// 1.17.1 第二輪（H2）：建立者本機**沒有**、但 B（`extStarsWritten` 暫存）有的小孩——建立者自己刪掉、
    /// 成員按［保留］寫回——中和成 B 的值，不是 0；B 沒有、vault 有的用 vault；都沒有（成員新建）照舊 0。
    /// 本機有的永遠用本機。成員記錄的星星值（999）一格都進不來。
    func testChildMissingLocallyButKnownToTheBaselineIsNeutralizedToTheBaseline() throws {
        let deletedHere = childId("deleted-here")
        let onlyVaulted = childId("only-vaulted")
        let local = [knownChild: StarsValue(currentStars: 5, totalStarsEarned: 5)]
        let baseline = [knownChild: StarsValue(currentStars: 77, totalStarsEarned: 77),
                        deletedHere: StarsValue(currentStars: 42, totalStarsEarned: 50, starsUpdatedAt: t0)]
        let vaulted = [onlyVaulted: StarsValue(currentStars: 9, totalStarsEarned: 12),
                       deletedHere: StarsValue(currentStars: 1, totalStarsEarned: 1)]
        let stars = MemberMergeGate.neutralizationStars(local: local, baseline: baseline, vaulted: vaulted)
        XCTAssertEqual(stars[knownChild]?.currentStars, 5, "本機有的用本機")
        XCTAssertEqual(stars[deletedHere]?.currentStars, 42, "本機沒有 → B")
        XCTAssertEqual(stars[onlyVaulted]?.currentStars, 9, "B 也沒有 → vault")
        XCTAssertNil(stars[memberChild], "成員新建的不在裡面 → 中和成 0")

        let dto = try record(snapshot: snapshot(children: [child(deletedHere, current: 999, total: 999, clock: t0),
                                                           child(memberChild, name: "沛沛", current: 999, total: 999,
                                                                 clock: t0)]))
        let merged = try XCTUnwrap(verdict(dto, roster: roster(), context: context(localStars: stars)).mergedSnapshot)
        let back = try XCTUnwrap(merged.children.first { $0.id == deletedHere })
        XCTAssertEqual(back.currentStars, 42)
        XCTAssertEqual(back.totalStarsEarned, 50)
        XCTAssertEqual(back.starsUpdatedAt, .distantPast, "時鐘照樣 distantPast：本機一側（或 V）一定贏")
        XCTAssertEqual(merged.children.first { $0.id == memberChild }?.currentStars, 0)
    }

    /// **合併不會把成員的星星值帶進來**：中和過的快照餵給真正的 `SnapshotMergeService`，
    /// 建立者的值一定贏；對照組（沒中和）則會被成員的較新時鐘蓋掉。
    func testMergeNeverImportsMemberStars() throws {
        let memberClock = at(-60)                   // 成員幾分鐘前才動過星星
        let creatorClock = at(-days(30))            // 建立者的星星時鐘舊得多
        let localSnapshot = snapshot(familyName: "建立者家庭",
                                     children: [child(knownChild, current: 50, total: 120, clock: creatorClock)])
        let memberContent = snapshot(children: [child(knownChild, current: 999, total: 999, clock: memberClock)])
        let dto = try record(snapshot: memberContent)
        let local = [knownChild: StarsValue(currentStars: 50, totalStarsEarned: 120,
                                            starsUpdatedAt: creatorClock)]

        let neutralized = try XCTUnwrap(verdict(dto, roster: roster(),
                                                context: context(localStars: local)).mergedSnapshot)
        let merged = SnapshotMergeService.merge(local: localSnapshot, remote: neutralized).merged
        XCTAssertEqual(merged.children.first?.currentStars, 50)
        XCTAssertEqual(merged.children.first?.totalStarsEarned, 120)

        // 對照組：少了 (g)，成員那一側的星星時鐘比較新 → 整組星星被 999 蓋掉（＝ F1／星星洗掉）。
        let unguarded = SnapshotMergeService.merge(local: localSnapshot, remote: memberContent).merged
        XCTAssertEqual(unguarded.children.first?.currentStars, 999,
                       "對照組失效代表這個測試已經證明不了 (g) 的必要性")
    }

    // MARK: - (h) 刪除偵測（6a 只算候選）

    /// 候選 ＝ 成員標記 − canonical 已有的標記，而且 `deletedAt` 已經過 (e) 的夾限。
    func testCandidateTombstonesAreMemberMinusCanonical() throws {
        let known = childId("tomb-known")
        let fresh = childId("tomb-new")
        let fastClock = t0.addingTimeInterval(days(365))
        let content = snapshot(children: [],
                               tombstones: [FamilySnapshotData.TombstoneSnap(id: known, kind: "template",
                                                                             deletedAt: t0),
                                            FamilySnapshotData.TombstoneSnap(id: fresh, kind: "reward",
                                                                             deletedAt: fastClock)])
        let dto = try record(snapshot: content)
        let ctx = context(canonicalTombstones: [MemberMergeGate.TombstoneKey(id: known, kind: "template")])
        let merged = try XCTUnwrap(verdict(dto, roster: roster(), context: ctx).merged)

        XCTAssertEqual(merged.candidateTombstones,
                       [CandidateTombstone(id: fresh, kind: "reward",
                                           deletedAt: t0.addingTimeInterval(MemberMergeGate.clockSkewAllowance),
                                           memberId: m1)])
    }

    /// 同一個 (id, kind) 已經在 canonical 上 → 不是候選（`deletedAt` 不同也一樣）。
    func testTombstoneAlreadyOnCanonicalIsNotACandidate() throws {
        let known = childId("tomb-known")
        let content = snapshot(tombstones: [FamilySnapshotData.TombstoneSnap(id: known, kind: "profile",
                                                                             deletedAt: at(-days(3)))])
        let dto = try record(snapshot: content)
        let ctx = context(canonicalTombstones: [MemberMergeGate.TombstoneKey(id: known, kind: "profile")])

        let merged = try XCTUnwrap(verdict(dto, roster: roster(), context: ctx).merged)
        XCTAssertTrue(merged.candidateTombstones.isEmpty)
    }

    /// 空實作一筆都不回報（＝6a 的行為，測試用；正式偵測器見 `CreatorDeletionDetectorTests`）。
    func testNoOpDetectorReportsNoNewDeletionsIn6a() throws {
        let candidates = [CandidateTombstone(id: childId("x"), kind: "template", deletedAt: t0, memberId: m1)]
        XCTAssertTrue(NoOpDeletionDetector().newDeletions(from: candidates,
                                                          preRound: snapshot(children: [child(knownChild)]),
                                                          known: KnownDeletions(),
                                                          localActivity: [:],
                                                          now: t0).isEmpty)
    }

    // MARK: - (i) 再一次 mayStillMerge（F15）

    /// 疊合迴圈的第一行就是 (i)：第一位之前就翻假 → 一位都不疊，`stoppedEarly`。
    func testFoldStopsBeforeTheFirstMemberWhenMayStillMergeIsFalse() throws {
        let canonical = snapshot(familyName: "canonical")
        let dto = try record(snapshot: snapshot(children: [child(knownChild)]),
                             events: [event("asg:a:award", child: knownChild)])
        let plan = MemberMergeGate.fold([evaluation(dto, roster: roster(), context: context())],
                                        canonical: canonical, mayStillMerge: { false })

        XCTAssertTrue(plan.stoppedEarly)
        XCTAssertEqual(plan.chain.count, 1, "只剩 canonical，一位成員都沒疊進去")
        XCTAssertTrue(plan.candidates.isEmpty)
        XCTAssertTrue(plan.absorbed.isEmpty)
    }

    /// 中途翻假：已經疊進去的保留，之後的一位都不碰。
    func testFoldChecksMayStillMergeBeforeEveryMember() throws {
        let first = try record(memberId: m1, modifiedAt: at(1),
                               snapshot: snapshot(children: [child(knownChild)]),
                               events: [event("asg:a:award", child: knownChild)])
        let second = try record(memberId: m2, modifiedAt: at(2), tag: "tag-2",
                                snapshot: snapshot(children: [child(knownChild)]),
                                events: [event("asg:b:award", child: knownChild)])
        let both = FamilyRoster(FamilyRosterPayload(members: [rosterMember(m1), rosterMember(m2)]))
        let ctx = context()
        var calls = 0
        let plan = MemberMergeGate.fold([evaluation(first, roster: both, context: ctx),
                                         evaluation(second, roster: both, context: ctx)],
                                        canonical: snapshot(familyName: "canonical"),
                                        mayStillMerge: { calls += 1; return calls == 1 })

        XCTAssertEqual(calls, 2, "每一位之前都要問一次")
        XCTAssertTrue(plan.stoppedEarly)
        XCTAssertEqual(plan.absorbed.map(\.memberId), [m1])
        XCTAssertEqual(plan.candidates.count, 1)
        XCTAssertEqual(plan.chain.count, 2)
    }

    // MARK: - 多位成員：疊好，最後只 apply 一次

    /// 鏈的順序＝canonical、然後成員依 `modificationDate` 由舊到新。
    func testChainIsCanonicalThenMembersOldestFirst() async throws {
        let older = try record(memberId: m1, modifiedAt: at(10),
                               snapshot: snapshot(familyName: "比較舊", children: [child(knownChild)]))
        let newer = try record(memberId: m2, modifiedAt: at(20), tag: "tag-2",
                               snapshot: snapshot(familyName: "比較新", children: [child(knownChild)]))
        let both = FamilyRoster(FamilyRosterPayload(members: [rosterMember(m1), rosterMember(m2)]))
        let ctx = context(now: at(100))
        let evaluations = await MemberMergeGate.prepare([newer, older], roster: both, in: ctx)
        let plan = MemberMergeGate.fold(evaluations, canonical: snapshot(familyName: "canonical"),
                                        mayStillMerge: { true })

        XCTAssertEqual(plan.chain.map(\.familyName), ["canonical", "比較舊", "比較新"])
        // PR7 驗收必修 3：合併過內容的那一位也帶著記錄上的暱稱（名單要更新 label）。
        // 1.17.1 第二輪（M12）：也帶記錄的 modificationDate（名單的 lastSeenAt 記它）。
        XCTAssertEqual(plan.absorbed, [MemberMergeGate.AbsorbedMember(memberId: m1, recordChangeTag: "tag-1",
                                                                      label: "媽媽的 iPhone", modificationDate: at(10)),
                                       MemberMergeGate.AbsorbedMember(memberId: m2, recordChangeTag: "tag-2",
                                                                      label: "媽媽的 iPhone", modificationDate: at(20))])
        XCTAssertFalse(plan.stoppedEarly)
    }

    /// `modificationDate` 相同時以 memberId 決勝：順序必須是決定性的
    ///（內容仲裁是最後寫入者勝，順序會改變結果）。
    func testOrderIsDeterministicWhenModificationDatesTie() throws {
        let a = try record(memberId: m1, modifiedAt: at(5))
        let b = try record(memberId: m2, modifiedAt: at(5), tag: "tag-2")
        XCTAssertEqual(MemberMergeGate.ordered([b, a]).compactMap(\.memberId), [m1, m2])
        XCTAssertEqual(MemberMergeGate.ordered([a, b]).compactMap(\.memberId), [m1, m2])
    }

    /// 疊好之後只 apply 一次：整條鏈依序折疊，最後一位的內容贏（最後寫入者勝）。
    func testChainFoldsIntoASingleApply() throws {
        let canonical = snapshot(familyName: "canonical",
                                 children: [child(knownChild, current: 5, total: 5, clock: at(-days(30)))])
        let older = try record(memberId: m1, modifiedAt: at(10),
                               snapshot: snapshot(familyName: "比較舊",
                                                  children: [child(knownChild, name: "舊名字", clock: at(10))]))
        let newer = try record(memberId: m2, modifiedAt: at(20), tag: "tag-2",
                               snapshot: snapshot(familyName: "比較新",
                                                  children: [child(knownChild, name: "新名字", clock: at(20))]))
        let both = FamilyRoster(FamilyRosterPayload(members: [rosterMember(m1), rosterMember(m2)]))
        let ctx = context(now: at(100),
                          localStars: [knownChild: StarsValue(currentStars: 5, totalStarsEarned: 5,
                                                              starsUpdatedAt: at(-days(30)))])
        let plan = MemberMergeGate.fold([evaluation(older, roster: both, context: ctx),
                                         evaluation(newer, roster: both, context: ctx)],
                                        canonical: canonical, mayStillMerge: { true })

        // 呼叫端要做的事：拿**正式的**疊合實作（`SnapshotMergeService.foldingChain`：本機匯出當 local、
        // 每一折都帶 localActivity）把整條鏈折成一份，最後只 apply 一次——測試裡不自己寫疊合迴圈。
        let local = snapshot(familyName: "本機",
                             children: [child(knownChild, name: "本機名字", current: 5, total: 5, clock: at(-days(30)))])
        let folded = SnapshotMergeService.foldingChain(local: local, remotes: plan.chain, localActivity: [:]).merged
        XCTAssertEqual(folded.children.count, 1)
        XCTAssertEqual(folded.children.first?.name, "新名字")
        XCTAssertEqual(folded.children.first?.currentStars, 5, "疊了兩位成員，星星一顆都沒被帶進來")
        XCTAssertEqual(plan.mergedCount, 2)
    }

    /// 同一條鏈進真的 store：`mergeRemoteChain` 只 apply 一次——小孩只有一列、名字是最後一位的、
    /// 星星還是本機的（(g) 中和 ＋ 疊合都走正式實作）。
    @MainActor
    func testChainLandsInTheStoreThroughMergeRemoteChain() throws {
        let canonical = snapshot(familyName: "canonical",
                                 children: [child(knownChild, current: 5, total: 5, clock: at(-days(30)))])
        let older = try record(memberId: m1, modifiedAt: at(10),
                               snapshot: snapshot(familyName: "比較舊",
                                                  children: [child(knownChild, name: "舊名字", current: 77, total: 77, clock: at(10))]))
        let newer = try record(memberId: m2, modifiedAt: at(20), tag: "tag-2",
                               snapshot: snapshot(familyName: "比較新",
                                                  children: [child(knownChild, name: "新名字", current: 99, total: 99, clock: at(20))]))
        let both = FamilyRoster(FamilyRosterPayload(members: [rosterMember(m1), rosterMember(m2)]))
        let ctx = context(now: at(100),
                          localStars: [knownChild: StarsValue(currentStars: 5, totalStarsEarned: 5,
                                                              starsUpdatedAt: at(-days(30)))])
        let plan = MemberMergeGate.fold([evaluation(older, roster: both, context: ctx),
                                         evaluation(newer, roster: both, context: ctx)],
                                        canonical: canonical, mayStillMerge: { true })
        XCTAssertEqual(plan.chain.count, 3)

        let world = try makeWorld(childId: knownChild, name: "本機名字", stars: 5, clock: at(-days(30)))
        let suite = "MemberMergeGateTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try SnapshotMergeService.mergeRemoteChain(plan.chain, into: world.family, context: world.context,
                                                  pendingDefaults: defaults)

        let children = try world.context.fetch(FetchDescriptor<UserProfile>()).filter { $0.role == .child }
        XCTAssertEqual(children.count, 1, "疊三份快照只 apply 一次，同一個小孩只有一列")
        XCTAssertEqual(children.first?.id, knownChild)
        XCTAssertEqual(children.first?.name, "新名字", "內容仲裁是最後寫入者勝")
        XCTAssertEqual(children.first?.currentStars, 5, "成員快照裡的 77／99 一顆都進不來（(g) 中和）")
        XCTAssertEqual(children.first?.totalStarsEarned, 5)
        XCTAssertTrue(PendingChildDeletions.ids(in: defaults).isEmpty)
    }

    private struct World {
        var container: ModelContainer
        var context: ModelContext
        var family: Family
    }

    @MainActor
    private func makeWorld(childId: UUID, name: String, stars: Int, clock: Date) throws -> World {
        let schema = Schema([
            Family.self, UserProfile.self, TaskTemplate.self,
            TaskAssignment.self, TaskInstance.self, Reward.self,
            RewardRedemption.self, StreakRecord.self, Achievement.self,
            LevelDefinition.self, GrowthRecord.self, PenaltyRecord.self,
            DiaryEntry.self,
            TravelTrip.self, TravelPlace.self, TravelPhoto.self,
        ])
        let container = try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)]
        )
        let context = container.mainContext
        let family = Family(name: "本機家庭", parentPIN: "0000")
        context.insert(family)
        let child = UserProfile(family: family, name: name, role: .child, avatarName: "bear")
        context.insert(child)
        child.id = childId
        child.currentStars = stars
        child.totalStarsEarned = stars
        child.starsUpdatedAt = clock
        child.updatedAt = clock
        try context.save()
        return World(container: container, context: context, family: family)
    }

    // MARK: - 步驟 3a：這一筆要解到什麼程度

    /// `recordChangeTag == absorbedTag` → 內容不再解、不再合，**事件照常解**
    ///（上一輪可能把事件留成 `heldForMissingChild`，整筆跳過會讓星星最多遲到 30 天）。
    func testAbsorbedTagSkipsContentButStillReadsEvents() throws {
        let dto = try record(tag: "tag-7",
                             snapshot: snapshot(children: [child(knownChild)]),
                             events: [event("asg:a:award", child: knownChild)])
        let absorbed = roster(absorbedTag: "tag-7")

        XCTAssertEqual(MemberMergeGate.decodePolicy(for: dto, roster: absorbed), .eventsOnly)
        let verdict = verdict(dto, roster: absorbed, context: context())
        XCTAssertEqual(verdict.skipReason, .alreadyAbsorbed)
        XCTAssertEqual(verdict.events.count, 1)
    }

    /// 1.17.1 第二輪（M12）：名單要記的是**記錄的 modificationDate**——fold 把它帶到 `sighted`／`absorbed`
    /// （以前名單記讀到的 now，讀得到記錄就天天刷新，「久未同步」永遠不出現）。
    func testFoldCarriesTheRecordModificationDateForTheRoster() throws {
        let absorbedDto = try record(modifiedAt: at(-days(10)), tag: "tag-8",
                                     snapshot: snapshot(children: [child(knownChild)]))
        let sightedDto = try record(memberId: m2, modifiedAt: at(-days(40)), tag: "tag-7",
                                    snapshot: snapshot(children: [child(knownChild)]))
        let roster = roster(extra: [rosterMember(m2, absorbedTag: "tag-7")])
        let ctx = context(now: t0)
        let plan = MemberMergeGate.fold([evaluation(absorbedDto, roster: roster, context: ctx),
                                         evaluation(sightedDto, roster: roster, context: ctx)],
                                        canonical: nil, mayStillMerge: { true })

        XCTAssertEqual(plan.absorbed.map(\.modificationDate), [at(-days(10))])
        XCTAssertEqual(plan.sighted.map(\.memberId), [m2])
        XCTAssertEqual(plan.sighted.map(\.modificationDate), [at(-days(40))])
    }

    /// 標記不同 → 照常解、照常合。
    func testDifferentChangeTagIsDecodedAndMerged() throws {
        let dto = try record(tag: "tag-8", snapshot: snapshot(children: [child(knownChild)]))
        let absorbed = roster(absorbedTag: "tag-7")

        XCTAssertEqual(MemberMergeGate.decodePolicy(for: dto, roster: absorbed), .full)
        XCTAssertTrue(verdict(dto, roster: absorbed, context: context()).isMerge)
    }

    /// `idle` 而且沒有事件 → 整筆跳過（連事件都不解），診斷是「記錄上沒有內容」。
    func testIdleRecordIsSkippedEntirely() throws {
        let dto = try record(state: MemberRecordState.idle)
        XCTAssertEqual(MemberMergeGate.decodePolicy(for: dto, roster: roster()), MemberMergeGate.DecodePolicy.none)

        let verdict = verdict(dto, roster: roster(), context: context())
        XCTAssertEqual(verdict.skipReason, .noContent)
        XCTAssertTrue(verdict.events.isEmpty)
    }

    /// `idle` 但記錄上還有事件 → 照樣解事件（比規格保守一級：寧可多解一次，也不要把星星丟掉）。
    func testIdleRecordThatStillCarriesEventsIsStillRead() throws {
        let dto = try record(state: MemberRecordState.idle,
                             events: [event("asg:a:award", child: knownChild)])
        XCTAssertEqual(MemberMergeGate.decodePolicy(for: dto, roster: roster()), .eventsOnly)
        XCTAssertEqual(verdict(dto, roster: roster(), context: context()).events.count, 1)
    }

    /// dataJSON 解不開（不是版本問題）→ 不合併、不覆寫，事件照常收。
    func testUndecodableContentKeepsTheEvents() throws {
        var dto = try record(events: [event("asg:a:award", child: knownChild)])
        dto.dataJSON = Data("{ 這不是快照 }".utf8)
        let verdict = verdict(dto, roster: roster(), context: context())

        XCTAssertEqual(verdict.skipReason, .undecodableContent)
        XCTAssertEqual(verdict.events.count, 1)
    }

    // MARK: - 背景解碼

    /// `prepare` 會排序、會解碼，而且解完之後 `record` 不再留著那 200–300 KB。
    func testPrepareSortsAndDropsTheHeavyFields() async throws {
        let older = try record(memberId: m1, modifiedAt: at(10),
                               snapshot: snapshot(children: [child(knownChild)]),
                               events: [event("asg:a:award", child: knownChild)])
        let newer = try record(memberId: m2, modifiedAt: at(20), tag: "tag-2",
                               snapshot: snapshot(children: [child(knownChild)]))
        let both = FamilyRoster(FamilyRosterPayload(members: [rosterMember(m1), rosterMember(m2)]))
        let evaluations = await MemberMergeGate.prepare([newer, older], roster: both, in: context(now: at(100)))

        XCTAssertEqual(evaluations.compactMap(\.memberId), [m1, m2])
        XCTAssertTrue(evaluations.allSatisfy { $0.verdict.isMerge })

        let prepared = MemberMergeGate.decode(older, policy: .full)
        XCTAssertNil(prepared.record.dataJSON)
        XCTAssertNil(prepared.record.starEventsJSON)
        XCTAssertNotNil(prepared.snapshot)
        XCTAssertEqual(prepared.events.count, 1)
    }

    // MARK: - 工具

    private func evaluation(_ dto: MemberRecordDTO,
                            roster: FamilyRoster,
                            context ctx: MemberMergeGate.Context) -> MemberMergeGate.Evaluation {
        let prepared = MemberMergeGate.decode(dto, policy: MemberMergeGate.decodePolicy(for: dto, roster: roster))
        return MemberMergeGate.Evaluation(memberId: prepared.memberId,
                                          recordName: prepared.recordName,
                                          recordChangeTag: prepared.recordChangeTag,
                                          modificationDate: prepared.modificationDate,
                                          label: prepared.label,
                                          issues: prepared.issues,
                                          verdict: MemberMergeGate.evaluate(prepared, roster: roster, in: ctx))
    }
}
