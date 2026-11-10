import XCTest
@testable import KidHabitTracker

/// S4 unit tests for the pure v4 merge engine (`SnapshotMergeService.merge`).
///
/// Ported from the S1 self-verification harness (scratchpad merge_harness,
/// 19 checks) and extended with the S3 growth-record merge/tombstone cases.
/// No CloudKit, no ModelContext — both snapshots are constructed literally
/// and every assertion targets the returned `MergeResolution`.
final class SnapshotMergeTests: XCTestCase {

    // Recent timestamps — tombstones older than 180 days are (correctly)
    // pruned by Tombstone.normalized, so fixtures must stay inside the window.
    private let t0 = Date().addingTimeInterval(-7200)        // older
    private let t1 = Date().addingTimeInterval(-3600)        // newer
    private let t2 = Date()                                   // newest

    // MARK: Fixtures

    private func makeSnap(
        templates: [FamilySnapshotData.TemplateSnap] = [],
        rewards: [FamilySnapshotData.RewardSnap] = [],
        children: [FamilySnapshotData.ChildSnap] = [],
        tombstones: [FamilySnapshotData.TombstoneSnap]? = nil,
        instances: [FamilySnapshotData.InstanceSnap]? = nil,
        redemptions: [FamilySnapshotData.RedemptionSnap]? = nil,
        penalties: [FamilySnapshotData.PenaltySnap]? = nil,
        penaltyCapEnabled: Bool? = nil,
        penaltyCap: Int? = nil,
        penaltySettingsUpdatedAt: Date? = nil,
        travelShareURL: String? = nil,
        travelShareUpdatedAt: Date? = nil,
        travelShareGeneration: Int? = nil,
        travelOwnerRecordName: String? = nil
    ) -> FamilySnapshotData {
        FamilySnapshotData(
            version: 4, exportedAt: Date(), familyName: "測試家庭",
            levelDefinitions: [], taskTemplates: templates, rewards: rewards,
            children: children, tombstones: tombstones, instances: instances,
            redemptions: redemptions, achievements: nil,
            penalties: penalties,
            penaltyCapEnabled: penaltyCapEnabled,
            penaltyCap: penaltyCap,
            penaltySettingsUpdatedAt: penaltySettingsUpdatedAt,
            travelShareURL: travelShareURL,
            travelShareUpdatedAt: travelShareUpdatedAt,
            travelShareGeneration: travelShareGeneration,
            travelOwnerRecordName: travelOwnerRecordName
        )
    }

    /// 1.16 旅行共享欄位四件組的快照（其他欄位全空）。
    private func shareSnap(url: String?, at: Date?, gen: Int?, owner: String?) -> FamilySnapshotData {
        makeSnap(
            travelShareURL: url, travelShareUpdatedAt: at,
            travelShareGeneration: gen, travelOwnerRecordName: owner
        )
    }

    private func penalty(
        _ id: UUID, childId: UUID? = nil, reason: String = "沒收拾玩具",
        stars: Int = 2, redeemedStars: Int = 0,
        makeupInstanceId: UUID? = nil, makeupTitle: String? = nil,
        status: String = "active", updatedAt: Date?
    ) -> FamilySnapshotData.PenaltySnap {
        .init(id: id, childId: childId, reason: reason, stars: stars,
              redeemedStars: redeemedStars, makeupInstanceId: makeupInstanceId,
              makeupTitle: makeupTitle, status: status,
              createdAt: t0, updatedAt: updatedAt)
    }

    private func template(
        _ id: UUID, _ title: String, points: Int = 1, updatedAt: Date?,
        builtinKey: String? = nil
    ) -> FamilySnapshotData.TemplateSnap {
        .init(id: id, title: title, taskDescription: nil, iconName: "circle",
              category: "chores", difficulty: "easy", pointValue: points,
              requiresProof: false, sortOrder: 0, updatedAt: updatedAt,
              builtinKey: builtinKey)
    }

    private func child(
        _ id: UUID, _ name: String, stars: Int, total: Int, updatedAt: Date?,
        starsUpdatedAt: Date? = nil,
        avatar: String = "figure.child",
        growthRecords: [FamilySnapshotData.GrowthSnap]? = nil
    ) -> FamilySnapshotData.ChildSnap {
        .init(id: id, name: name, avatarName: avatar, currentStars: stars,
              totalStarsEarned: total, currentStreak: 0, longestStreak: 0,
              assignments: [], updatedAt: updatedAt, streakUpdatedAt: nil,
              starsUpdatedAt: starsUpdatedAt,
              lastCompletedDate: nil, lastDailyBonusDate: nil,
              lastDailyBonusAmount: nil, bonusHistory: nil, birthDate: nil,
              gender: nil, growthRecords: growthRecords)
    }

    private func growth(
        _ id: UUID, daysAgo: Int = 10, heightCm: Double?, weightKg: Double? = nil,
        updatedAt: Date?
    ) -> FamilySnapshotData.GrowthSnap {
        .init(id: id,
              date: Calendar.current.date(byAdding: .day, value: -daysAgo, to: Date())!,
              heightCm: heightCm, weightKg: weightKg, note: nil, updatedAt: updatedAt)
    }

    // MARK: 1. updatedAt arbitration

    func testUpdatedAtArbitrationNewerWinsAndNilIsDistantPast() {
        let id = UUID()
        let newer = makeSnap(templates: [template(id, "本機新標題", updatedAt: t1)])
        let older = makeSnap(templates: [template(id, "遠端舊標題", updatedAt: t0)])

        // 1a newer wins when local is newer
        let res = SnapshotMergeService.merge(local: newer, remote: older)
        XCTAssertEqual(res.merged.taskTemplates.first?.title, "本機新標題")

        // 1b newer wins when remote is newer
        let res2 = SnapshotMergeService.merge(local: older, remote: newer)
        XCTAssertEqual(res2.merged.taskTemplates.first?.title, "本機新標題")

        // 1c nil counts as .distantPast and loses to any timestamp
        let localNil = makeSnap(templates: [template(id, "無時間戳", updatedAt: nil)])
        let res3 = SnapshotMergeService.merge(local: localNil, remote: newer)
        XCTAssertEqual(res3.merged.taskTemplates.first?.title, "本機新標題")
    }

    // MARK: 2. v3 snapshot compatibility

    func testV3SnapshotDecodesAndLosesToLocalEdits() throws {
        let id = UUID()
        // Legacy v3 payload: no updatedAt, no tombstones — and it still
        // carries the PIN fields v4 dropped (they must be ignored).
        let v3JSON = """
        {"version":3,"exportedAt":"2026-01-01T00:00:00Z","familyName":"舊家庭",
         "parentPINHash":"h","parentPINSalt":"s","levelDefinitions":[],
         "taskTemplates":[{"id":"\(id.uuidString)","title":"V3標題","iconName":"circle",
           "category":"chores","difficulty":"easy","pointValue":1,"requiresProof":false}],
         "rewards":[],"children":[]}
        """.data(using: .utf8)!

        // 2a decodes through the production decoder (iso8601, PIN keys dropped)
        let remote = try JSONDecoder.snapshotDecoder.decode(FamilySnapshotData.self, from: v3JSON)
        XCTAssertNil(remote.tombstones)
        XCTAssertNil(remote.taskTemplates.first?.updatedAt)

        // 2b local edit (has a timestamp) beats the v3 remote (nil timestamp)
        let local = makeSnap(templates: [template(id, "本機編輯過", updatedAt: t0)])
        let res = SnapshotMergeService.merge(local: local, remote: remote)
        XCTAssertEqual(res.merged.taskTemplates.first?.title, "本機編輯過")
    }

    // MARK: 3–4. Tombstones

    func testTombstoneKillsOlderEntityAndListsUnion() {
        let id = UUID()
        let local = makeSnap(tombstones: [.init(id: id, kind: "template", deletedAt: t1)])
        let remote = makeSnap(templates: [template(id, "已被刪的", updatedAt: t0)])
        let res = SnapshotMergeService.merge(local: local, remote: remote)

        // 3a deleted entity does not resurrect into merged
        XCTAssertTrue(res.merged.taskTemplates.isEmpty)
        // 3b the tombstone survives in the union
        XCTAssertTrue(res.merged.tombstones?.contains { $0.id == id } == true)
    }

    func testEntityEditedAfterTombstoneResurrectsAndErasesIt() {
        let id = UUID()
        let local = makeSnap(tombstones: [.init(id: id, kind: "template", deletedAt: t0)])
        let remote = makeSnap(templates: [template(id, "刪除後重建", updatedAt: t1)])
        let res = SnapshotMergeService.merge(local: local, remote: remote)

        // 4a the newer entity survives ("deleted then re-created")
        XCTAssertEqual(res.merged.taskTemplates.first?.title, "刪除後重建")
        // 4b and its tombstone is dropped
        XCTAssertFalse(res.merged.tombstones?.contains { $0.id == id } == true)
    }

    // MARK: 5. Task instances

    func testInstanceStatusRankWinsAndLocalInstancesNeverVanish() {
        let iid = UUID(); let aid = UUID()
        let localApproved = FamilySnapshotData.InstanceSnap(
            id: iid, assignmentId: aid, date: t0, status: "approved",
            pointsAwarded: 3, submittedAt: t0, reviewedAt: t0, updatedAt: t0)
        // Newer timestamp but shallower progress — must still lose.
        let remoteSubmitted = FamilySnapshotData.InstanceSnap(
            id: iid, assignmentId: aid, date: t0, status: "submitted",
            pointsAwarded: 0, submittedAt: t1, reviewedAt: nil, updatedAt: t2)
        let localOnly = FamilySnapshotData.InstanceSnap(
            id: UUID(), assignmentId: aid, date: t0, status: "pending",
            pointsAwarded: 0, submittedAt: nil, reviewedAt: nil, updatedAt: t0)

        let res = SnapshotMergeService.merge(
            local: makeSnap(instances: [localApproved, localOnly]),
            remote: makeSnap(instances: [remoteSubmitted]))

        // 5a approved (rank 4) beats submitted (rank 2) despite older updatedAt
        let winner = res.merged.instances?.first { $0.id == iid }
        XCTAssertEqual(winner?.status, "approved")
        XCTAssertEqual(winner?.pointsAwarded, 3)
        // 5b a local-only instance is never dropped (history is sacred)
        XCTAssertTrue(res.merged.instances?.contains { $0.id == localOnly.id } == true)
        // 5c and it flips hasLocalOnlyContent so the caller pushes back up
        XCTAssertTrue(res.hasLocalOnlyContent)
    }

    // MARK: 6. Child stars (B1/B2: dedicated starsUpdatedAt clock, no max())

    func testChildStarsGroupArbitratesOnStarsClockWithUpdatedAtFallback() {
        let cid = UUID()
        // Neither side carries starsUpdatedAt (pre-1.8 data) → the stars
        // clock falls back to each side's profile updatedAt: local (t1)
        // beats remote (t0) and takes the WHOLE group — including
        // totalStarsEarned, which is no longer max()-protected (B2).
        let local = makeSnap(children: [child(cid, "阿倢", stars: 40, total: 120, updatedAt: t1)])
        let remote = makeSnap(children: [child(cid, "阿倢", stars: 55, total: 130, updatedAt: t0)])
        let res = SnapshotMergeService.merge(local: local, remote: remote)
        let merged = res.merged.children.first

        // 6a currentStars follows the newer stars clock (fallback: local t1)
        XCTAssertEqual(merged?.currentStars, 40)
        // 6b totalStarsEarned follows the SAME winner — no max() resurrection
        XCTAssertEqual(merged?.totalStarsEarned, 120)

        // 6c an explicit starsUpdatedAt beats the other side's fallback:
        // remote awarded stars at t2 while local only has profile edits (t1).
        let localEdit = makeSnap(children: [child(cid, "阿倢", stars: 40, total: 120, updatedAt: t1)])
        let remoteAward = makeSnap(children: [
            child(cid, "阿倢", stars: 55, total: 130, updatedAt: t0, starsUpdatedAt: t2)
        ])
        let res2 = SnapshotMergeService.merge(local: localEdit, remote: remoteAward)
        XCTAssertEqual(res2.merged.children.first?.currentStars, 55)
        XCTAssertEqual(res2.merged.children.first?.totalStarsEarned, 130)
        // 6d and the winner's clock travels into the merged snapshot
        XCTAssertEqual(res2.merged.children.first?.starsUpdatedAt, t2)
    }

    func testAvatarChangeDoesNotClobberFreshStarAward() {
        let cid = UUID()
        // B1 regression case: the child changed their doodle avatar on this
        // device at t2 (profile updatedAt bumps, stars clock does NOT),
        // while the parent's device awarded stars at t1 (stars clock bumps).
        // Profile group must follow local (avatar), stars group must follow
        // remote (award) — under the old whole-group rule the avatar change
        // would have evaporated the freshly awarded stars.
        let local = makeSnap(children: [
            child(cid, "阿倢", stars: 40, total: 120, updatedAt: t2,
                  starsUpdatedAt: t0, avatar: "face.smiling")
        ])
        let remote = makeSnap(children: [
            child(cid, "阿倢", stars: 45, total: 125, updatedAt: t1,
                  starsUpdatedAt: t1, avatar: "figure.child")
        ])
        let res = SnapshotMergeService.merge(local: local, remote: remote)
        let merged = res.merged.children.first

        // profile group → local (newer updatedAt): avatar survives
        XCTAssertEqual(merged?.avatarName, "face.smiling")
        XCTAssertEqual(merged?.updatedAt, t2)
        // stars group → remote (newer starsUpdatedAt): award survives
        XCTAssertEqual(merged?.currentStars, 45)
        XCTAssertEqual(merged?.totalStarsEarned, 125)
        XCTAssertEqual(merged?.starsUpdatedAt, t1)
    }

    func testLegitimateStarDeductionIsNotBouncedBack() {
        let cid = UUID()
        // B2 regression case: remote revoked today's daily bonus at t2 —
        // BOTH currentStars and totalStarsEarned legitimately went DOWN
        // (55→50, 130→125). The old max() guard would have bounced
        // totalStarsEarned back to 130 on every merge; the stars clock must
        // let the deduction stand.
        let local = makeSnap(children: [
            child(cid, "阿倢", stars: 55, total: 130, updatedAt: t1, starsUpdatedAt: t1)
        ])
        let remote = makeSnap(children: [
            child(cid, "阿倢", stars: 50, total: 125, updatedAt: t1, starsUpdatedAt: t2)
        ])
        let res = SnapshotMergeService.merge(local: local, remote: remote)
        let merged = res.merged.children.first

        XCTAssertEqual(merged?.currentStars, 50)
        XCTAssertEqual(merged?.totalStarsEarned, 125)
    }

    // MARK: 7. Redemptions

    func testRedemptionDecidedBeatsUndecided() {
        let rid = UUID(); let cid = UUID()
        let undecided = FamilySnapshotData.RedemptionSnap(
            id: rid, childId: cid, rewardId: nil, rewardTitle: "小玩具", pointsSpent: 50,
            status: "requested", requestedAt: t0, decidedAt: nil, updatedAt: t2)  // newer but undecided
        let decided = FamilySnapshotData.RedemptionSnap(
            id: rid, childId: cid, rewardId: nil, rewardTitle: "小玩具", pointsSpent: 50,
            status: "approved", requestedAt: t0, decidedAt: t1, updatedAt: t1)
        let res = SnapshotMergeService.merge(
            local: makeSnap(redemptions: [undecided]),
            remote: makeSnap(redemptions: [decided]))

        // 7a the decided side wins even against a newer updatedAt
        XCTAssertEqual(res.merged.redemptions?.first?.status, "approved")
    }

    // MARK: 8. hasLocalOnlyContent

    func testHasLocalOnlyContentFalseWhenRemoteIsSuperset() {
        let id = UUID()
        let shared = [template(id, "共同任務", updatedAt: t0)]
        let res = SnapshotMergeService.merge(
            local: makeSnap(templates: shared),
            remote: makeSnap(templates: shared + [template(UUID(), "遠端多的", updatedAt: t0)]))

        // 8a nothing local-only → no push-back needed
        XCTAssertFalse(res.hasLocalOnlyContent)
        // 8b remote extra content lands in merged
        XCTAssertEqual(res.merged.taskTemplates.count, 2)
    }

    // MARK: 9. Same-title seed convergence

    func testSameTitleDifferentIdSeedsConvergeOnRemoteId() {
        let localSeed = template(UUID(), "刷牙", updatedAt: t0)
        let remoteSeed = template(UUID(), "刷牙", updatedAt: t1)
        let res = SnapshotMergeService.merge(
            local: makeSnap(templates: [localSeed]),
            remote: makeSnap(templates: [remoteSeed]))

        // 9a same-title seeds align via the fallback key — no duplicate 刷牙
        XCTAssertEqual(res.merged.taskTemplates.count, 1)
        // 9b canonical identity converges on the cloud's (remote) id
        XCTAssertEqual(res.merged.taskTemplates.first?.id, remoteSeed.id)
    }

    // MARK: 10. Growth records (S3 entity through the standard rules)

    func testGrowthRecordNewerUpdatedAtWinsAndTieKeepsLocal() {
        let cid = UUID(); let gid = UUID()
        let local = makeSnap(children: [
            child(cid, "阿倢", stars: 0, total: 0, updatedAt: t0,
                  growthRecords: [growth(gid, heightCm: 120.0, updatedAt: t0)])
        ])
        let remote = makeSnap(children: [
            child(cid, "阿倢", stars: 0, total: 0, updatedAt: t0,
                  growthRecords: [growth(gid, heightCm: 121.5, updatedAt: t1)])
        ])
        let res = SnapshotMergeService.merge(local: local, remote: remote)
        XCTAssertEqual(res.merged.children.first?.growthRecords?.first?.heightCm, 121.5)

        // Equal updatedAt → local wins (documented tie-break).
        let tieLocal = makeSnap(children: [
            child(cid, "阿倢", stars: 0, total: 0, updatedAt: t0,
                  growthRecords: [growth(gid, heightCm: 118.0, updatedAt: t1)])
        ])
        let tieRemote = makeSnap(children: [
            child(cid, "阿倢", stars: 0, total: 0, updatedAt: t0,
                  growthRecords: [growth(gid, heightCm: 119.0, updatedAt: t1)])
        ])
        let tieRes = SnapshotMergeService.merge(local: tieLocal, remote: tieRemote)
        XCTAssertEqual(tieRes.merged.children.first?.growthRecords?.first?.heightCm, 118.0)
    }

    func testGrowthTombstoneBlocksResurrectionAndSentencesLocalCopy() {
        let cid = UUID(); let gid = UUID()
        // Both devices still hold the record, but local deleted it at t1
        // (newer than the record's last edit t0).
        let local = makeSnap(
            children: [child(cid, "阿倢", stars: 0, total: 0, updatedAt: t0,
                             growthRecords: [growth(gid, heightCm: 120.0, updatedAt: t0)])],
            tombstones: [.init(id: gid, kind: "growth", deletedAt: t1)]
        )
        let remote = makeSnap(children: [
            child(cid, "阿倢", stars: 0, total: 0, updatedAt: t0,
                  growthRecords: [growth(gid, heightCm: 120.0, updatedAt: t0)])
        ])
        let res = SnapshotMergeService.merge(local: local, remote: remote)

        // Record must not resurrect into the merged snapshot…
        XCTAssertEqual(res.merged.children.first?.growthRecords?.contains { $0.id == gid }, false)
        // …the local SwiftData copy is sentenced for deletion…
        XCTAssertTrue(res.deleteGrowthRecordIds.contains(gid))
        // …and the tombstone stays for other devices.
        XCTAssertTrue(res.merged.tombstones?.contains { $0.id == gid && $0.kind == "growth" } == true)
    }

    func testGrowthRecordEditedAfterTombstoneRevives() {
        let cid = UUID(); let gid = UUID()
        let local = makeSnap(
            children: [child(cid, "阿倢", stars: 0, total: 0, updatedAt: t0)],
            tombstones: [.init(id: gid, kind: "growth", deletedAt: t0)]
        )
        // Remote re-created/edited the record after the deletion.
        let remote = makeSnap(children: [
            child(cid, "阿倢", stars: 0, total: 0, updatedAt: t0,
                  growthRecords: [growth(gid, heightCm: 122.0, updatedAt: t1)])
        ])
        let res = SnapshotMergeService.merge(local: local, remote: remote)

        XCTAssertEqual(res.merged.children.first?.growthRecords?.first?.id, gid)
        XCTAssertTrue(res.deleteGrowthRecordIds.isEmpty)
        XCTAssertFalse(res.merged.tombstones?.contains { $0.id == gid } == true)
    }

    func testLocalOnlyGrowthRecordTriggersPushBack() {
        let cid = UUID()
        let local = makeSnap(children: [
            child(cid, "阿倢", stars: 0, total: 0, updatedAt: t0,
                  growthRecords: [growth(UUID(), heightCm: 120.0, updatedAt: t0)])
        ])
        let remote = makeSnap(children: [
            child(cid, "阿倢", stars: 0, total: 0, updatedAt: t0)
        ])
        let res = SnapshotMergeService.merge(local: local, remote: remote)

        XCTAssertEqual(res.merged.children.first?.growthRecords?.count, 1)
        XCTAssertTrue(res.hasLocalOnlyContent)
    }

    // MARK: 11. Penalties (1.9 約定 — id pairing, rank-first, tombstones)

    func testPenaltyRemoteOnlyLandsAndLocalOnlyPushesBack() {
        let cid = UUID()
        // 11a a record the other device created lands in merged.
        let remoteOnly = makeSnap(penalties: [penalty(UUID(), childId: cid, updatedAt: t1)])
        let res = SnapshotMergeService.merge(local: makeSnap(), remote: remoteOnly)
        XCTAssertEqual(res.merged.penalties?.count, 1)

        // 11b a local-only record survives and flips hasLocalOnlyContent.
        let localOnly = makeSnap(penalties: [penalty(UUID(), childId: cid, updatedAt: t1)])
        let res2 = SnapshotMergeService.merge(local: localOnly, remote: makeSnap())
        XCTAssertEqual(res2.merged.penalties?.count, 1)
        XCTAssertTrue(res2.hasLocalOnlyContent)
    }

    func testPenaltyEqualRankNewerUpdatedAtWins() {
        let pid = UUID(); let cid = UUID()
        // Same rank (both active): the reason edit with the newer clock wins.
        let localSnap = makeSnap(penalties: [
            penalty(pid, childId: cid, reason: "沒收拾玩具", updatedAt: t0)
        ])
        let remoteSnap = makeSnap(penalties: [
            penalty(pid, childId: cid, reason: "動手推人", updatedAt: t1)
        ])
        let res = SnapshotMergeService.merge(local: localSnap, remote: remoteSnap)
        XCTAssertEqual(res.merged.penalties?.first?.reason, "動手推人")
    }

    func testPenaltyStatusNeverDowngrades() {
        let pid = UUID(); let cid = UUID()
        // Local already redeemed (older clock) vs remote still active
        // (NEWER clock) — rank must beat updatedAt so the redemption and its
        // given-back stars can't be re-armed by a stale device.
        let localSnap = makeSnap(penalties: [
            penalty(pid, childId: cid, redeemedStars: 2, status: "redeemed", updatedAt: t0)
        ])
        let remoteSnap = makeSnap(penalties: [
            penalty(pid, childId: cid, status: "active", updatedAt: t2)
        ])
        let res = SnapshotMergeService.merge(local: localSnap, remote: remoteSnap)
        XCTAssertEqual(res.merged.penalties?.first?.status, "redeemed")
        XCTAssertEqual(res.merged.penalties?.first?.redeemedStars, 2)

        // Mirrored direction: remote redeemed beats a newer local active.
        let res2 = SnapshotMergeService.merge(local: remoteSnap, remote: localSnap)
        XCTAssertEqual(res2.merged.penalties?.first?.status, "redeemed")
    }

    func testPenaltyTombstoneDeletesAndBlocksResurrection() {
        let pid = UUID(); let cid = UUID()
        // Local revoked (tombstoned) at t1; remote still holds the record
        // (last touched t0). It must die on both sides.
        let localSnap = makeSnap(
            tombstones: [.init(id: pid, kind: "penalty", deletedAt: t1)],
            penalties: [penalty(pid, childId: cid, updatedAt: t0)]
        )
        let remoteSnap = makeSnap(penalties: [penalty(pid, childId: cid, updatedAt: t0)])
        let res = SnapshotMergeService.merge(local: localSnap, remote: remoteSnap)

        XCTAssertEqual(res.merged.penalties?.isEmpty, true)
        XCTAssertTrue(res.deletePenaltyIds.contains(pid))
        XCTAssertTrue(res.merged.tombstones?.contains { $0.id == pid && $0.kind == "penalty" } == true)
    }

    func testSnapshotWithoutPenaltiesDecodesAndMerges() throws {
        // A 1.8-era v4 snapshot has no penalties / cap keys at all — it must
        // decode with nils and merge cleanly against a local that has both.
        let v4JSON = """
        {"version":4,"exportedAt":"2026-07-01T00:00:00Z","familyName":"舊家庭",
         "levelDefinitions":[],"taskTemplates":[],"rewards":[],"children":[]}
        """.data(using: .utf8)!
        let remote = try JSONDecoder.snapshotDecoder.decode(FamilySnapshotData.self, from: v4JSON)
        XCTAssertNil(remote.penalties)
        XCTAssertNil(remote.penaltyCapEnabled)

        let localSnap = makeSnap(
            penalties: [penalty(UUID(), childId: UUID(), updatedAt: t1)],
            penaltyCapEnabled: true, penaltyCap: 5, penaltySettingsUpdatedAt: t1
        )
        let res = SnapshotMergeService.merge(local: localSnap, remote: remote)
        XCTAssertEqual(res.merged.penalties?.count, 1)
        XCTAssertEqual(res.merged.penaltyCap, 5)
        XCTAssertTrue(res.hasLocalOnlyContent)
    }

    // MARK: 12. Penalty settings clock

    func testPenaltySettingsNewerClockWinsAndNilLoses() {
        // Remote adjusted the cap later → remote's settings win.
        let localSnap = makeSnap(penaltyCapEnabled: true, penaltyCap: 5, penaltySettingsUpdatedAt: t0)
        let remoteSnap = makeSnap(penaltyCapEnabled: false, penaltyCap: 3, penaltySettingsUpdatedAt: t1)
        let res = SnapshotMergeService.merge(local: localSnap, remote: remoteSnap)
        XCTAssertEqual(res.merged.penaltyCapEnabled, false)
        XCTAssertEqual(res.merged.penaltyCap, 3)
        XCTAssertEqual(res.merged.penaltySettingsUpdatedAt, t1)

        // A nil clock (device that never touched the settings) loses to any
        // set value.
        let untouched = makeSnap()
        let res2 = SnapshotMergeService.merge(local: untouched, remote: localSnap)
        XCTAssertEqual(res2.merged.penaltyCap, 5)
        let res3 = SnapshotMergeService.merge(local: localSnap, remote: untouched)
        XCTAssertEqual(res3.merged.penaltyCap, 5)
        XCTAssertTrue(res3.hasLocalOnlyContent)
    }

    // MARK: 14. builtinKey identity (1.10 batch 0)

    func testBuiltinKeyAlignsSeedsAcrossLanguagesWithoutSplitting() {
        // Two devices seeded the SAME built-in under different UUIDs and
        // different (localized) titles. The stable key must pair them into
        // one entity — the exact split the 1.10 migration exists to prevent.
        let localSeed = template(UUID(), "刷牙", updatedAt: t0, builtinKey: "brush_teeth")
        let remoteSeed = template(UUID(), "Brush teeth", updatedAt: t1, builtinKey: "brush_teeth")
        let res = SnapshotMergeService.merge(
            local: makeSnap(templates: [localSeed]),
            remote: makeSnap(templates: [remoteSeed]))

        XCTAssertEqual(res.merged.taskTemplates.count, 1, "same key must never split")
        // Canonical identity converges on the cloud's (remote) id; the
        // newer side's title wins the LWW field arbitration.
        XCTAssertEqual(res.merged.taskTemplates.first?.id, remoteSeed.id)
        XCTAssertEqual(res.merged.taskTemplates.first?.title, "Brush teeth")
        XCTAssertEqual(res.merged.taskTemplates.first?.builtinKey, "brush_teeth")
    }

    func testKeylessLegacySideStillPairsByTitleWithKeyedSide() {
        // Transition window: this device runs 1.10 (key backfilled), the
        // other still runs 1.8/1.9 (its snapshot has no builtinKey), and
        // both seeded the zh-Hant title. They must STILL pair by title —
        // this is why builtinKey is a separate pairing pass and not a
        // combined "key ?? title" fallback key (which would compare
        // "brush_teeth" against "刷牙" and split).
        let localSeed = template(UUID(), "刷牙", updatedAt: t1, builtinKey: "brush_teeth")
        let remoteSeed = template(UUID(), "刷牙", updatedAt: t0)   // pre-1.10 side
        let res = SnapshotMergeService.merge(
            local: makeSnap(templates: [localSeed]),
            remote: makeSnap(templates: [remoteSeed]))

        XCTAssertEqual(res.merged.taskTemplates.count, 1)
        // And the key survives the pairing even though the LWW winner (the
        // key-less remote id is canonical) never carried one.
        XCTAssertEqual(res.merged.taskTemplates.first?.builtinKey, "brush_teeth")
    }

    func testBuiltinKeyIsNeverStrippedByKeylessLWWWinner() {
        // Same entity id on both sides; the other (pre-1.10) device edited
        // it more recently, so it wins every LWW field — but builtinKey is
        // identity metadata merged by "non-nil wins", not LWW, so the local
        // backfilled key must survive into the merged snapshot.
        let id = UUID()
        let local = template(id, "刷牙", updatedAt: t0, builtinKey: "brush_teeth")
        let remote = template(id, "刷牙加漱口", updatedAt: t1)   // key-less winner
        let res = SnapshotMergeService.merge(
            local: makeSnap(templates: [local]),
            remote: makeSnap(templates: [remote]))

        XCTAssertEqual(res.merged.taskTemplates.first?.title, "刷牙加漱口")
        XCTAssertEqual(res.merged.taskTemplates.first?.builtinKey, "brush_teeth")
    }

    func testSnapshotWithBuiltinKeyRoundTripsAndLegacyDecodesToNil() throws {
        // Encode → decode keeps the key.
        let snap = makeSnap(templates: [
            template(UUID(), "刷牙", updatedAt: t0, builtinKey: "brush_teeth")
        ])
        let data = try JSONEncoder.snapshotEncoder.encode(snap)
        let decoded = try JSONDecoder.snapshotDecoder.decode(FamilySnapshotData.self, from: data)
        XCTAssertEqual(decoded.taskTemplates.first?.builtinKey, "brush_teeth")

        // Pre-1.10 JSON (no builtinKey anywhere) decodes with nil keys —
        // additive-field rule, same as the penalties fields.
        let legacyJSON = """
        {"version":4,"exportedAt":"2026-07-01T00:00:00Z","familyName":"舊家庭",
         "levelDefinitions":[{"order":0,"name":"小種子","requiredStars":0,"iconName":"leaf"}],
         "taskTemplates":[{"title":"刷牙","iconName":"circle","category":"chores",
           "difficulty":"easy","pointValue":1,"requiresProof":false}],
         "rewards":[],"children":[]}
        """.data(using: .utf8)!
        let legacy = try JSONDecoder.snapshotDecoder.decode(FamilySnapshotData.self, from: legacyJSON)
        XCTAssertNil(legacy.taskTemplates.first?.builtinKey)
        XCTAssertNil(legacy.levelDefinitions.first?.builtinKey)
    }

    // MARK: 13. Makeup instances travel through the standard instance rules

    func testMakeupInstanceRankWinsAndFieldsSurvive() {
        let iid = UUID(); let cid = UUID()
        let localPending = FamilySnapshotData.InstanceSnap(
            id: iid, assignmentId: nil, date: t0, status: "pending",
            pointsAwarded: 0, submittedAt: nil, reviewedAt: nil, updatedAt: t2,
            isMakeup: true, makeupTitle: "幫忙擦桌子", makeupPointValue: 2, childId: cid)
        // Older clock but deeper progress — must win, keeping makeup fields.
        let remoteSubmitted = FamilySnapshotData.InstanceSnap(
            id: iid, assignmentId: nil, date: t0, status: "submitted",
            pointsAwarded: 0, submittedAt: t1, reviewedAt: nil, updatedAt: t1,
            isMakeup: true, makeupTitle: "幫忙擦桌子", makeupPointValue: 2, childId: cid)

        let res = SnapshotMergeService.merge(
            local: makeSnap(instances: [localPending]),
            remote: makeSnap(instances: [remoteSubmitted]))
        let winner = res.merged.instances?.first { $0.id == iid }
        XCTAssertEqual(winner?.status, "submitted")
        XCTAssertEqual(winner?.isMakeup, true)
        XCTAssertEqual(winner?.makeupPointValue, 2)
        XCTAssertEqual(winner?.childId, cid)
    }

    // MARK: 15. 旅行回憶家庭共享欄位（1.16 PR1）：owner 選舉／接手仲裁

    func testTravelShareSameGenerationLoserDoesNotOverwriteWinner() {
        // 兩台裝置同時首開、各自建了 share（同 generation 1）。本機較晚建好 →
        // 本機落選：merged 整組採遠端（URL／owner／時間戳），且不推回。
        let local = shareSnap(url: "https://www.icloud.com/share/LOCAL", at: t1, gen: 1, owner: "_local")
        let remote = shareSnap(url: "https://www.icloud.com/share/REMOTE", at: t0, gen: 1, owner: "_remote")
        let res = SnapshotMergeService.merge(local: local, remote: remote)
        XCTAssertEqual(res.merged.travelShareURL, "https://www.icloud.com/share/REMOTE")
        XCTAssertEqual(res.merged.travelOwnerRecordName, "_remote")
        XCTAssertEqual(res.merged.travelShareGeneration, 1)
        XCTAssertEqual(res.merged.travelShareUpdatedAt, t0)
        XCTAssertFalse(res.hasLocalOnlyContent)

        // 落選者的 URL 不會混進 merged（整組取同一側）
        XCTAssertNotEqual(res.merged.travelShareURL, local.travelShareURL)
        XCTAssertNotEqual(res.merged.travelOwnerRecordName, local.travelOwnerRecordName)
    }

    func testTravelShareRemoteNilNeverClearsLocal() throws {
        // 1.15 裝置上傳的快照根本沒有這幾個 key（解碼成 nil）→ 本機值保留並推回。
        let v4JSON = """
        {"version":4,"exportedAt":"2026-09-01T00:00:00Z","familyName":"舊家庭",
         "levelDefinitions":[],"taskTemplates":[],"rewards":[],"children":[]}
        """.data(using: .utf8)!
        let legacy = try JSONDecoder.snapshotDecoder.decode(FamilySnapshotData.self, from: v4JSON)
        XCTAssertNil(legacy.travelShareURL)
        XCTAssertNil(legacy.travelShareGeneration)

        let local = shareSnap(url: "https://www.icloud.com/share/OWNER", at: t0, gen: 1, owner: "_owner")
        let res = SnapshotMergeService.merge(local: local, remote: legacy)
        XCTAssertEqual(res.merged.travelShareURL, "https://www.icloud.com/share/OWNER")
        XCTAssertEqual(res.merged.travelShareUpdatedAt, t0)
        XCTAssertEqual(res.merged.travelShareGeneration, 1)
        XCTAssertEqual(res.merged.travelOwnerRecordName, "_owner")
        XCTAssertTrue(res.hasLocalOnlyContent)

        // 反向：本機沒有、遠端有 → 直接採用遠端、不推回
        let res2 = SnapshotMergeService.merge(local: legacy, remote: local)
        XCTAssertEqual(res2.merged.travelShareURL, "https://www.icloud.com/share/OWNER")
        XCTAssertEqual(res2.merged.travelOwnerRecordName, "_owner")
        XCTAssertFalse(res2.hasLocalOnlyContent)

        // 兩邊都沒有 → 全 nil、不推回
        let res3 = SnapshotMergeService.merge(local: makeSnap(), remote: legacy)
        XCTAssertNil(res3.merged.travelShareURL)
        XCTAssertNil(res3.merged.travelShareUpdatedAt)
        XCTAssertNil(res3.merged.travelShareGeneration)
        XCTAssertNil(res3.merged.travelOwnerRecordName)
        XCTAssertFalse(res3.hasLocalOnlyContent)

        // 匯出時新 key 真的會寫出（1.16 裝置之間才傳得到）
        let data = try JSONEncoder.snapshotEncoder.encode(res.merged)
        let json = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(json.contains("\"travelShareURL\""))
        XCTAssertTrue(json.contains("\"travelShareGeneration\""))
    }

    func testTravelShareHigherGenerationTakesOverEvenWhenNewer() {
        // owner 消失後 participant 接手：generation 2 雖然時間較晚，仍贏過 generation 1。
        let old = shareSnap(url: "https://www.icloud.com/share/OLD", at: t0, gen: 1, owner: "_old")
        let takeover = shareSnap(url: "https://www.icloud.com/share/NEW", at: t2, gen: 2, owner: "_new")
        let res = SnapshotMergeService.merge(local: old, remote: takeover)
        XCTAssertEqual(res.merged.travelShareURL, "https://www.icloud.com/share/NEW")
        XCTAssertEqual(res.merged.travelShareGeneration, 2)
        XCTAssertEqual(res.merged.travelOwnerRecordName, "_new")
        XCTAssertEqual(res.merged.travelShareUpdatedAt, t2)
        XCTAssertFalse(res.hasLocalOnlyContent)

        // 反過來：本機是接手者 → 本機贏並推回（遠端還拿著舊世代）
        let res2 = SnapshotMergeService.merge(local: takeover, remote: old)
        XCTAssertEqual(res2.merged.travelShareURL, "https://www.icloud.com/share/NEW")
        XCTAssertEqual(res2.merged.travelShareGeneration, 2)
        XCTAssertTrue(res2.hasLocalOnlyContent)

        // generation nil（只有 URL 的舊列）輸給任何有世代的值——即使 nil 那側較早
        let legacy = shareSnap(url: "https://www.icloud.com/share/LEGACY", at: t0, gen: nil, owner: nil)
        let res3 = SnapshotMergeService.merge(local: legacy, remote: old)
        XCTAssertEqual(res3.merged.travelShareURL, "https://www.icloud.com/share/OLD")
        XCTAssertEqual(res3.merged.travelShareGeneration, 1)
        XCTAssertFalse(res3.hasLocalOnlyContent)
    }

    /// 1.16 決策 (b)：檔案匯入在 merge 前剝掉四個 travelShare 欄位——匯出檔帶著別人家
    /// 的 URL／較高的 generation 也不能改變本機 Family 的共享狀態。
    func testFileImportStrippedSnapshotNeverTouchesLocalTravelShareClaim() throws {
        let foreign = shareSnap(url: "https://www.icloud.com/share/STRANGER", at: t0, gen: 9, owner: "_stranger")
        let stripped = foreign.strippingTravelShare()
        XCTAssertNil(stripped.travelShareURL)
        XCTAssertNil(stripped.travelShareUpdatedAt)
        XCTAssertNil(stripped.travelShareGeneration)
        XCTAssertNil(stripped.travelOwnerRecordName)
        XCTAssertEqual(stripped.familyName, foreign.familyName, "其他欄位原樣保留")

        // 本機還沒建過共享：匯入後仍然全 nil（不會去 accept 陌生人的 share）
        let res = SnapshotMergeService.merge(local: makeSnap(), remote: stripped)
        XCTAssertNil(res.merged.travelShareURL)
        XCTAssertNil(res.merged.travelShareGeneration)
        XCTAssertNil(res.merged.travelOwnerRecordName)

        // 本機已是 owner（generation 1）：匯入 generation 9 的檔也搶不走
        let mine = shareSnap(url: "https://www.icloud.com/share/MINE", at: t1, gen: 1, owner: "_me")
        let res2 = SnapshotMergeService.merge(local: mine, remote: stripped)
        XCTAssertEqual(res2.merged.travelShareURL, "https://www.icloud.com/share/MINE")
        XCTAssertEqual(res2.merged.travelShareGeneration, 1)
        XCTAssertEqual(res2.merged.travelOwnerRecordName, "_me")
        XCTAssertEqual(res2.merged.travelShareUpdatedAt, t1)

        // 對照：沒剝的話（加入代碼路徑）generation 9 會贏——證明剝欄位是必要的
        let res3 = SnapshotMergeService.merge(local: mine, remote: foreign)
        XCTAssertEqual(res3.merged.travelShareURL, "https://www.icloud.com/share/STRANGER")

        // 剝過的快照經 JSON 往返仍不帶這四個 key
        let data = try JSONEncoder.snapshotEncoder.encode(stripped)
        let json = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertFalse(json.contains("\"travelShareURL\""))
        XCTAssertFalse(json.contains("\"travelOwnerRecordName\""))
    }

    func testTravelShareSameGenerationEarlierUpdatedAtWins() {
        // 同 generation：較早建好的贏。本機較早 → 本機贏並推回；遠端較早 → 遠端贏。
        let early = shareSnap(url: "https://www.icloud.com/share/EARLY", at: t0, gen: 1, owner: "_early")
        let late = shareSnap(url: "https://www.icloud.com/share/LATE", at: t1, gen: 1, owner: "_late")
        let res = SnapshotMergeService.merge(local: early, remote: late)
        XCTAssertEqual(res.merged.travelShareURL, "https://www.icloud.com/share/EARLY")
        XCTAssertEqual(res.merged.travelOwnerRecordName, "_early")
        XCTAssertTrue(res.hasLocalOnlyContent)

        let res2 = SnapshotMergeService.merge(local: late, remote: early)
        XCTAssertEqual(res2.merged.travelShareURL, "https://www.icloud.com/share/EARLY")
        XCTAssertEqual(res2.merged.travelOwnerRecordName, "_early")
        XCTAssertFalse(res2.hasLocalOnlyContent)

        // updatedAt nil 視為最晚 → 輸給有時間戳的那側
        let noClock = shareSnap(url: "https://www.icloud.com/share/NOCLOCK", at: nil, gen: 1, owner: "_x")
        let res3 = SnapshotMergeService.merge(local: noClock, remote: late)
        XCTAssertEqual(res3.merged.travelShareURL, "https://www.icloud.com/share/LATE")
        XCTAssertFalse(res3.hasLocalOnlyContent)

        // 完全相同 → 保留本機、不推回（穩態不會一直上傳）
        let res4 = SnapshotMergeService.merge(local: early, remote: early)
        XCTAssertEqual(res4.merged.travelShareURL, "https://www.icloud.com/share/EARLY")
        XCTAssertFalse(res4.hasLocalOnlyContent)

        // 同世代、同時間戳、不同 URL → 兩邊各自算都得到同一個答案（字串較小者）
        let tieA = shareSnap(url: "https://www.icloud.com/share/A", at: t0, gen: 1, owner: "_a")
        let tieB = shareSnap(url: "https://www.icloud.com/share/B", at: t0, gen: 1, owner: "_b")
        XCTAssertEqual(SnapshotMergeService.merge(local: tieA, remote: tieB).merged.travelShareURL, tieA.travelShareURL)
        XCTAssertEqual(SnapshotMergeService.merge(local: tieB, remote: tieA).merged.travelShareURL, tieA.travelShareURL)
    }

    func testTravelShareNilGenerationLosesToGenerationZero() {
        // 引擎若從 0 起算世代：只有 URL、沒有世代的舊列（時間戳較早）不能靠
        // 「同世代比時間戳」贏過真正的 generation-0 owner——nil 輸給任何值，包括 0
        //（`?? 0` 的寫法會讓 nil 與 0 打平、落到時間戳比較）。
        let legacy = shareSnap(url: "https://www.icloud.com/share/LEGACY", at: t0, gen: nil, owner: nil)
        let genZero = shareSnap(url: "https://www.icloud.com/share/ZERO", at: t1, gen: 0, owner: "_zero")
        let res = SnapshotMergeService.merge(local: legacy, remote: genZero)
        XCTAssertEqual(res.merged.travelShareURL, "https://www.icloud.com/share/ZERO")
        XCTAssertEqual(res.merged.travelShareGeneration, 0)
        XCTAssertEqual(res.merged.travelOwnerRecordName, "_zero")
        XCTAssertEqual(res.merged.travelShareUpdatedAt, t1)
        XCTAssertFalse(res.hasLocalOnlyContent)

        let res2 = SnapshotMergeService.merge(local: genZero, remote: legacy)
        XCTAssertEqual(res2.merged.travelShareURL, "https://www.icloud.com/share/ZERO")
        XCTAssertEqual(res2.merged.travelShareGeneration, 0)
        XCTAssertTrue(res2.hasLocalOnlyContent)

        // 兩側都沒有世代（都是只有 URL 的舊列）才退回比時間戳：較早者贏
        let legacyLate = shareSnap(url: "https://www.icloud.com/share/LEGACY-LATE", at: t1, gen: nil, owner: nil)
        XCTAssertEqual(SnapshotMergeService.merge(local: legacy, remote: legacyLate).merged.travelShareURL, legacy.travelShareURL)
        XCTAssertEqual(SnapshotMergeService.merge(local: legacyLate, remote: legacy).merged.travelShareURL, legacy.travelShareURL)
        XCTAssertNil(SnapshotMergeService.merge(local: legacyLate, remote: legacy).merged.travelShareGeneration)
    }

    func testTravelShareSameURLAndClockDifferentOwnerConvergesOnBothDevices() {
        // 同 URL、同世代、同時間戳、只有 owner 字串不同（例如 PR2 的 owner 名稱在
        // 兩台裝置解析出不同字串）：兩邊各自算都要得到同一個答案，否則
        // performSync 每輪無條件上傳 merged 快照，公有庫的 owner 欄位會在兩台之間
        // 每輪翻轉、永不收斂（只比 URL 的 tie-break 兩邊都判本機贏）。
        let url = "https://www.icloud.com/share/SAME"
        let a = shareSnap(url: url, at: t0, gen: 1, owner: "_aaa")
        let b = shareSnap(url: url, at: t0, gen: 1, owner: "_bbb")
        let ab = SnapshotMergeService.merge(local: a, remote: b)
        let ba = SnapshotMergeService.merge(local: b, remote: a)
        XCTAssertEqual(ab.merged.travelOwnerRecordName, "_aaa")
        XCTAssertEqual(ba.merged.travelOwnerRecordName, "_aaa")
        XCTAssertEqual(ab.merged.travelShareURL, url)
        XCTAssertEqual(ba.merged.travelShareURL, url)
        XCTAssertEqual(ab.merged.travelShareUpdatedAt, t0)
        XCTAssertEqual(ba.merged.travelShareGeneration, 1)
        // 持有較小 owner 的那台判本機贏（推回一次），另一台判遠端贏（不推）——
        // 不會兩台都推。
        XCTAssertTrue(ab.hasLocalOnlyContent)
        XCTAssertFalse(ba.hasLocalOnlyContent)

        // 第二輪（兩台都已拿到 _aaa）→ 穩態：不再推回
        let steady = SnapshotMergeService.merge(local: ba.merged, remote: ab.merged)
        XCTAssertEqual(steady.merged.travelOwnerRecordName, "_aaa")
        XCTAssertFalse(steady.hasLocalOnlyContent)
    }
}

// MARK: - 1.17.5 整理卡審查補修 P1：墓碑只殺自己的 id，不順著標題配對殺掉活著的另一個 id

extension SnapshotMergeTests {

    private func childWith(_ id: UUID, assignments: [FamilySnapshotData.AssignmentSnap]) -> FamilySnapshotData.ChildSnap {
        .init(id: id, name: "哥哥", avatarName: "figure.child", currentStars: 0,
              totalStarsEarned: 0, currentStreak: 0, longestStreak: 0,
              assignments: assignments, updatedAt: t0, streakUpdatedAt: nil,
              starsUpdatedAt: nil,
              lastCompletedDate: nil, lastDailyBonusDate: nil,
              lastDailyBonusAmount: nil, bonusHistory: nil, birthDate: nil,
              gender: nil, growthRecords: nil)
    }

    private func rewardSnap(_ id: UUID, _ title: String, updatedAt: Date?) -> FamilySnapshotData.RewardSnap {
        .init(id: id, title: title, iconName: "gift.fill", cost: 5, tier: "small",
              rewardDescription: nil, sortOrder: 0, updatedAt: updatedAt, builtinKey: nil)
    }

    /// (i) 本機只剩 A、遠端還有 A＋B（同標題不同 id）、本機墓碑 B → 只剩 A，A 不被停用。
    func testDedupeTombstoneDropsRemoteDuplicate() {
        let a = UUID(), b = UUID()
        let local = makeSnap(templates: [template(a, "字體端正", updatedAt: t0)],
                             tombstones: [.init(id: b, kind: "template", deletedAt: t1)])
        let remote = makeSnap(templates: [template(a, "字體端正", updatedAt: t0), template(b, "字體端正", updatedAt: t0)])
        let res = SnapshotMergeService.merge(local: local, remote: remote)
        XCTAssertEqual(res.merged.taskTemplates.map(\.id), [a])
        XCTAssertTrue(res.deactivateTemplateIds.isEmpty)
    }

    /// (ii) 本機只有 A（墓碑 B）、遠端只有 B（按標題配對）→ 留 A（id 仍是 A），A 不被停用、指派不被改指 B。
    func testTombstoneDoesNotKillLiveRowPairedByTitle() {
        let a = UUID(), b = UUID(), kid = UUID()
        let assignment = FamilySnapshotData.AssignmentSnap(id: UUID(), templateId: a, templateTitle: "字體端正",
                                                           recurrenceRule: "daily", isActive: true, updatedAt: t0)
        let local = makeSnap(templates: [template(a, "字體端正", updatedAt: t0)],
                             children: [childWith(kid, assignments: [assignment])],
                             tombstones: [.init(id: b, kind: "template", deletedAt: t1)])
        let remote = makeSnap(templates: [template(b, "字體端正", updatedAt: t0)])
        let res = SnapshotMergeService.merge(local: local, remote: remote)
        XCTAssertEqual(res.merged.taskTemplates.map(\.id), [a], "墓碑只殺 B，A 留著")
        XCTAssertTrue(res.deactivateTemplateIds.isEmpty, "A 沒被停用")
        XCTAssertEqual(res.merged.children.first?.assignments.first?.templateId, a, "沒有 remap 到 B")
    }

    /// (iii) 既有行為：本機有 A＋B、遠端只有 A＋遠端墓碑 B → B 停用。
    func testRemoteTombstoneStillKillsLocalDuplicate() {
        let a = UUID(), b = UUID()
        let local = makeSnap(templates: [template(a, "字體端正", updatedAt: t0), template(b, "字體端正", updatedAt: t0)])
        let remote = makeSnap(templates: [template(a, "字體端正", updatedAt: t0)],
                              tombstones: [.init(id: b, kind: "template", deletedAt: t1)])
        let res = SnapshotMergeService.merge(local: local, remote: remote)
        XCTAssertEqual(res.merged.taskTemplates.map(\.id), [a])
        XCTAssertEqual(res.deactivateTemplateIds, [b])
    }

    /// (iv) 指揮官決定：本機 A 在 B 的墓碑之後又被編輯、遠端只有 B（早於墓碑）→ 用 B 自己的時間判它的墓碑：
    /// 只留 A（id 仍是 A），不 remap、不停用，B 的墓碑也不被當成復活丟掉。
    func testTombstoneJudgedByRemoteRowsOwnClock() {
        let a = UUID(), b = UUID(), kid = UUID()
        let assignment = FamilySnapshotData.AssignmentSnap(id: UUID(), templateId: a, templateTitle: "字體端正",
                                                           recurrenceRule: "daily", isActive: true, updatedAt: t0)
        let local = makeSnap(templates: [template(a, "字體端正", updatedAt: t2)],
                             children: [childWith(kid, assignments: [assignment])],
                             tombstones: [.init(id: b, kind: "template", deletedAt: t1)])
        let remote = makeSnap(templates: [template(b, "字體端正", updatedAt: t0)])
        let res = SnapshotMergeService.merge(local: local, remote: remote)
        XCTAssertEqual(res.merged.taskTemplates.map(\.id), [a])
        XCTAssertTrue(res.deactivateTemplateIds.isEmpty)
        XCTAssertEqual(res.merged.children.first?.assignments.first?.templateId, a, "沒有 remap 到 B")
        XCTAssertTrue(res.merged.tombstones?.contains { $0.id == b } == true, "B 的墓碑留著")
    }

    /// 獎勵同 (ii)。
    func testRewardTombstoneDoesNotKillLiveRowPairedByTitle() {
        let a = UUID(), b = UUID()
        let local = makeSnap(rewards: [rewardSnap(a, "貼紙", updatedAt: t0)],
                             tombstones: [.init(id: b, kind: "reward", deletedAt: t1)])
        let remote = makeSnap(rewards: [rewardSnap(b, "貼紙", updatedAt: t0)])
        let res = SnapshotMergeService.merge(local: local, remote: remote)
        XCTAssertEqual(res.merged.rewards.map(\.id), [a])
        XCTAssertTrue(res.deactivateRewardIds.isEmpty)
    }
}

// MARK: - 1.17.6 A-P1-2：星星時鐘缺值的規則（只有一側有 starsUpdatedAt → 有的那側贏）

extension SnapshotMergeTests {

    /// A 分區報告「最該補的情境測試」第 2 條：沒給過星的那一台（starsUpdatedAt nil）後來改了頭像（updatedAt t2），
    /// 不得帶著 0 顆星贏過另一台在 t1 剛給的 3 顆。
    func testOneSidedNilStarsClockLosesToExplicitClockEvenWithNewerProfile() {
        let cid = UUID()
        let local = makeSnap(children: [child(cid, "小寶", stars: 0, total: 0, updatedAt: t2, avatar: "face.smiling")])
        let remote = makeSnap(children: [child(cid, "小寶", stars: 3, total: 3, updatedAt: t0, starsUpdatedAt: t1)])
        let merged = SnapshotMergeService.merge(local: local, remote: remote).merged.children.first
        XCTAssertEqual(merged?.currentStars, 3, "有星星時鐘的一側贏，不看 profile updatedAt")
        XCTAssertEqual(merged?.totalStarsEarned, 3)
        XCTAssertEqual(merged?.starsUpdatedAt, t1, "贏家的時鐘跟著整組星星走")
        XCTAssertEqual(merged?.avatarName, "face.smiling", "profile 群組仍由較新的 updatedAt 決定")
    }

    /// 反向：本機有星星時鐘、遠端 nil 但 profile 較新 → 本機贏。
    func testOneSidedNilStarsClockOnRemoteLosesToLocalClock() {
        let cid = UUID()
        let local = makeSnap(children: [child(cid, "小寶", stars: 5, total: 9, updatedAt: t0, starsUpdatedAt: t0)])
        let remote = makeSnap(children: [child(cid, "小寶", stars: 0, total: 0, updatedAt: t2)])
        let merged = SnapshotMergeService.merge(local: local, remote: remote).merged.children.first
        XCTAssertEqual(merged?.currentStars, 5)
        XCTAssertEqual(merged?.totalStarsEarned, 9)
        XCTAssertEqual(merged?.starsUpdatedAt, t0)
    }

    /// 兩側都 nil：退回比 profile updatedAt（不變），平手留本機（不變）。
    func testBothNilStarsClocksStillFallBackToUpdatedAt() {
        let cid = UUID()
        let newerRemote = SnapshotMergeService.merge(
            local: makeSnap(children: [child(cid, "小寶", stars: 1, total: 1, updatedAt: t0)]),
            remote: makeSnap(children: [child(cid, "小寶", stars: 2, total: 2, updatedAt: t1)])
        ).merged.children.first
        XCTAssertEqual(newerRemote?.currentStars, 2)
        XCTAssertNil(newerRemote?.starsUpdatedAt, "nil 維持 nil")
        let tie = SnapshotMergeService.merge(
            local: makeSnap(children: [child(cid, "小寶", stars: 1, total: 1, updatedAt: t1)]),
            remote: makeSnap(children: [child(cid, "小寶", stars: 2, total: 2, updatedAt: t1)])
        ).merged.children.first
        XCTAssertEqual(tie?.currentStars, 1, "平手留本機")
        let explicitTie = SnapshotMergeService.merge(
            local: makeSnap(children: [child(cid, "小寶", stars: 1, total: 1, updatedAt: t0, starsUpdatedAt: t1)]),
            remote: makeSnap(children: [child(cid, "小寶", stars: 2, total: 2, updatedAt: t2, starsUpdatedAt: t1)])
        ).merged.children.first
        XCTAssertEqual(explicitTie?.currentStars, 1, "兩側時鐘相同也留本機")
    }
}

// MARK: - 1.17.6 A-P1-2 補修：建立者合併中和（`StarNeutralization.replacing`）的哨兵不得贏過本機 nil 時鐘

extension SnapshotMergeTests {

    /// 成員記錄經 §3.2 (g) 中和後星星群組是「本機值或 0」＋`starsUpdatedAt = .distantPast`（哨兵）。
    /// 本機小孩從沒動過星星時鐘（nil，新建小孩的預設），但星星不是 0：合併後星星與時鐘都要原樣保留。
    func testNeutralizedMemberStarsNeverBeatLocalNilStarsClock() {
        let cid = UUID()
        let local = makeSnap(children: [child(cid, "小寶", stars: 12, total: 30, updatedAt: t0)])
        let memberRaw = makeSnap(children: [child(cid, "小寶", stars: 99, total: 99, updatedAt: t2, starsUpdatedAt: t2)])

        // 實際呼叫端：建立者本機有這個小孩 → 換成本機值。
        let neutralized = MemberSnapshotCodec.neutralizingStars(
            memberRaw, to: [cid: StarsValue(currentStars: 12, totalStarsEarned: 30, starsUpdatedAt: nil)])
        XCTAssertEqual(neutralized.children.first?.starsUpdatedAt, .distantPast, "前置：中和寫的是哨兵")
        let merged = SnapshotMergeService.merge(local: local, remote: neutralized).merged.children.first
        XCTAssertEqual(merged?.currentStars, 12)
        XCTAssertEqual(merged?.totalStarsEarned, 30)
        XCTAssertNil(merged?.starsUpdatedAt, "哨兵不得取代本機的 nil 時鐘")

        // 防線：字典裡沒有這個小孩（中和成 0／0＋哨兵）也不得把本機星星洗成 0。
        let zeroed = MemberSnapshotCodec.neutralizingStars(memberRaw, to: [:])
        XCTAssertEqual(zeroed.children.first?.currentStars, 0, "前置：中和成 0")
        let merged0 = SnapshotMergeService.merge(local: local, remote: zeroed).merged.children.first
        XCTAssertEqual(merged0?.currentStars, 12)
        XCTAssertEqual(merged0?.totalStarsEarned, 30)
        XCTAssertNil(merged0?.starsUpdatedAt)
    }
}
