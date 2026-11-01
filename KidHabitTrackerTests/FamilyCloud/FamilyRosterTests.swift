import CloudKit
import XCTest
@testable import KidHabitTracker

/// 1.17 第 6a 個 PR：名單狀態機、新成員發現與核准、發現查詢的節流
/// （規格 §3.2 步驟 3／4a、§3.4、§3.5；SYNC_PR6A_DESIGN.md §3）。
///
/// 全部是純值運算，沒有 gateway、沒有 SwiftData：名單的正本在 `family-<code>` 的
/// `extRosterJSON`，這個檔案驗的是「這一輪到底改了名單的哪一格」。
/// 批次讀那一層薄殼（每批 5 筆、partialFailure 逐筆）在 `MemberRecordStoreTests` 第 8 節。
final class FamilyRosterTests: XCTestCase {

    private let code = "TESTCODE01"
    /// 建立者自己的 userRecordName（名單的持有者）。
    private let me = "_creator_A"
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    private func at(_ minutes: Double) -> Date { t0.addingTimeInterval(minutes * 60) }

    /// 一筆身分三者一致的成員記錄。
    private func record(_ memberId: String, label: String? = nil,
                        modifiedAt: Date? = nil, familyCode: String? = nil) -> MemberRecordDTO {
        var dto = MemberRecordDTO(recordName: "family-\(code)-m-\(memberId)")
        dto.creatorUserRecordName = memberId
        dto.memberId = memberId
        dto.familyCode = familyCode ?? code
        dto.label = label
        dto.modificationDate = modifiedAt ?? t0
        dto.recordChangeTag = "tag-\(memberId)"
        return dto
    }

    private func roster(_ members: [FamilyRosterPayload.Member]) -> FamilyRoster {
        FamilyRoster(FamilyRosterPayload(members: members))
    }

    private func member(_ memberId: String, status: String,
                        lastSeenAt: Date? = nil, absorbedTag: String? = nil) -> FamilyRosterPayload.Member {
        FamilyRosterPayload.Member(memberId: memberId,
                                   recordName: "family-\(code)-m-\(memberId)",
                                   status: status,
                                   firstSeenAt: t0,
                                   absorbedTag: absorbedTag,
                                   lastSeenAt: lastSeenAt)
    }

    /// 家長 PIN 的憑證：走真的那條路（`Family.verifyAndMigratePIN`），不是測試假貨。
    private func proof(pin: String = "1234", familyPIN: String = "1234") -> ParentPINProof? {
        ParentPINProof.verify(pin: pin, family: Family(name: "測試家庭", parentPIN: familyPIN), now: t0)
    }

    // MARK: - 1. 發現：新成員一律先 pending（§3.4）

    func testDiscoveredMemberStartsAsPendingAndIsNotMerged() throws {
        var roster = FamilyRoster(nil)
        let outcome = roster.discovered([record("_m1", label: "媽媽的 iPhone")],
                                        code: code, me: me, now: at(1))

        XCTAssertEqual(outcome.added, ["_m1"])
        XCTAssertEqual(outcome.unknownCount, 1)
        XCTAssertFalse(outcome.overflow)
        XCTAssertTrue(outcome.changed)

        let stored = try XCTUnwrap(roster.member(memberId: "_m1"))
        XCTAssertEqual(stored.status, MemberRosterStatus.pending)
        XCTAssertEqual(stored.label, "媽媽的 iPhone")
        XCTAssertEqual(stored.firstSeenAt, at(1))
        XCTAssertEqual(stored.lastSeenAt, at(1), "§3.2 步驟 4a：pending 只記最後出現時間")
        XCTAssertNil(stored.decidedAt)
        XCTAssertNil(stored.absorbedTag)

        XCTAssertTrue(roster.mergeTargets.isEmpty, "pending 不合併內容、不套用事件")
        XCTAssertEqual(roster.fetchTargets, ["family-\(code)-m-_m1"], "但下一輪照樣要讀他的記錄")
    }

    /// 已經在名單上的人再被查到：只更新 lastSeenAt／label，**狀態不動**。
    /// 1.17.1 第二輪（M12）：lastSeenAt 記**記錄的 modificationDate**（at(20)），不是查到的時間（at(30)）。
    func testDiscoveryOfAKnownMemberOnlyRefreshesTheTimestamp() throws {
        var roster = self.roster([member("_m1", status: MemberRosterStatus.active, lastSeenAt: t0)])
        let outcome = roster.discovered([record("_m1", label: "爸爸的 iPad", modifiedAt: at(20))],
                                        code: code, me: me, now: at(30))

        XCTAssertEqual(outcome.added, [])
        XCTAssertEqual(outcome.refreshed, ["_m1"])
        XCTAssertEqual(outcome.unknownCount, 0)
        let stored = try XCTUnwrap(roster.member(memberId: "_m1"))
        XCTAssertEqual(stored.status, MemberRosterStatus.active, "發現流程永遠不改狀態")
        XCTAssertEqual(stored.lastSeenAt, at(20), "記錄的修改時間（M12）")
        XCTAssertEqual(stored.label, "爸爸的 iPad")
    }

    /// F10：身分三者一致不過的整筆忽略，名單一格都不動。
    func testForgedRecordsAreIgnoredEntirely() {
        var forgedMemberId = record("_m1")
        forgedMemberId.memberId = "_someone_else"
        var squatted = MemberRecordDTO(recordName: "family-\(code)-m-_m2")
        squatted.creatorUserRecordName = "_squatter"
        squatted.memberId = "_squatter"
        squatted.familyCode = code
        let wrongFamily = record("_m3", familyCode: "OTHERCODE1")

        var roster = FamilyRoster(nil)
        let outcome = roster.discovered([forgedMemberId, squatted, wrongFamily], code: code, me: me, now: at(1))

        XCTAssertEqual(outcome.ignored, 3)
        XCTAssertEqual(outcome.added, [])
        XCTAssertEqual(outcome.unknownCount, 0, "驗證不過的不算「不明的加入要求」")
        XCTAssertTrue(roster.members.isEmpty)
    }

    /// 拿不到這台的 userRecordName → 整份結果不採用（fail-closed）。
    func testDiscoveryWithoutOurOwnIdentityChangesNothing() {
        var roster = FamilyRoster(nil)
        let outcome = roster.discovered([record("_m1")], code: code, me: nil, now: at(1))
        XCTAssertTrue(outcome.identityUnknown)
        XCTAssertEqual(outcome.added, [])
        XCTAssertTrue(roster.members.isEmpty)
    }

    /// §3.4：一輪最多 5 筆新 pending。
    func testAtMostFiveNewPendingPerRound() {
        var roster = FamilyRoster(nil)
        let records = (1...8).map { record(String(format: "_m%02d", $0), modifiedAt: at(Double($0))) }
        let outcome = roster.discovered(records, code: code, me: me, now: at(10))

        XCTAssertEqual(outcome.added.count, FamilyRoster.maxNewPendingPerRound)
        XCTAssertTrue(outcome.cappedThisRound)
        XCTAssertEqual(outcome.unknownCount, 8)
        XCTAssertEqual(outcome.added, ["_m01", "_m02", "_m03", "_m04", "_m05"],
                       "決定性順序：記錄的 modificationDate 由舊到新")
        XCTAssertEqual(roster.members.count, 5)
    }

    /// §3.4：名單總量上限 40。
    func testRosterStopsGrowingAtTheSizeLimit() {
        let existing = (1...38).map { member(String(format: "_e%02d", $0), status: MemberRosterStatus.active) }
        var roster = self.roster(existing)
        let outcome = roster.discovered((1...5).map { record(String(format: "_m%02d", $0), modifiedAt: at(Double($0))) },
                                        code: code, me: me, now: at(10))

        XCTAssertEqual(outcome.added.count, 2)
        XCTAssertTrue(outcome.rosterFull)
        XCTAssertEqual(roster.members.count, FamilyRoster.maxMembers)
    }

    /// §3.4「查詢結果太多」：不明的筆數達到 resultsLimit ＝ 查詢被截斷 →
    /// 只提示「代碼可能外流」，**這一輪一個 pending 都不加**（名單不被灌爆、記錄不被撐大）。
    func testTooManyUnknownRequestsMeanTheCodeMayHaveLeaked() throws {
        var roster = self.roster([member("_known", status: MemberRosterStatus.active, lastSeenAt: t0)])
        var records = (1...20).map { record(String(format: "_x%02d", $0), modifiedAt: at(Double($0))) }
        records.append(record("_known"))
        let outcome = roster.discovered(records, code: code, me: me, now: at(60),
                                        limit: MemberRecordStore.queryLimit)

        XCTAssertTrue(outcome.overflow)
        XCTAssertEqual(outcome.unknownCount, 20)
        XCTAssertEqual(outcome.added, [])
        XCTAssertEqual(roster.members.count, 1, "名單一筆都沒有長大")
        let known = try XCTUnwrap(roster.member(memberId: "_known"))
        // 1.17.1 第二輪（M12）：最後出現時間記記錄的 modificationDate（`record` 預設 t0），不是查到的 at(60)。
        XCTAssertEqual(known.lastSeenAt, t0, "已知成員的最後出現時間照樣更新")
    }

    // MARK: - 2. 核准：一定要家長 PIN（§3.4）

    func testApprovalRequiresTheParentPIN() throws {
        XCTAssertNil(ParentPINProof.verify(pin: "9999", family: Family(name: "家", parentPIN: "1234")),
                     "PIN 錯就拿不到憑證，核准在型別層面做不出來")
        let ok = try XCTUnwrap(proof())
        XCTAssertEqual(ok.verifiedAt, t0)
    }

    func testAllowMovesPendingToActiveAndOnlyThenIsItMerged() throws {
        var roster = self.roster([member("_m1", status: MemberRosterStatus.pending)])
        let outcome = roster.apply(.allow, memberId: "_m1", proof: try XCTUnwrap(proof()), at: at(5))

        XCTAssertEqual(outcome, .changed(status: MemberRosterStatus.active))
        let stored = try XCTUnwrap(roster.member(memberId: "_m1"))
        XCTAssertEqual(stored.status, MemberRosterStatus.active)
        XCTAssertEqual(stored.decidedAt, at(5))
        XCTAssertEqual(roster.mergeTargets.map(\.memberId), ["_m1"])
    }

    /// §3.4「不允許的成員會被設為 status＝removed」，而且 removed 是終點：
    /// 同一個 memberId 再被查到也不會自動回到 pending。
    func testDenyMakesRemovedAndRemovedIsTerminal() throws {
        var roster = self.roster([member("_m1", status: MemberRosterStatus.pending)])
        XCTAssertEqual(roster.apply(.deny, memberId: "_m1", proof: try XCTUnwrap(proof()), at: at(5)),
                       .changed(status: MemberRosterStatus.removed))

        let outcome = roster.discovered([record("_m1", label: "改了暱稱")], code: code, me: me, now: at(60))
        XCTAssertEqual(outcome.removedSeen, 1)
        XCTAssertEqual(outcome.added, [])
        XCTAssertFalse(outcome.changed, "被移除的人重寫記錄也刷不回名單")

        let stored = try XCTUnwrap(roster.member(memberId: "_m1"))
        XCTAssertEqual(stored.status, MemberRosterStatus.removed)
        XCTAssertNil(stored.lastSeenAt)
        XCTAssertNil(stored.label)
        XCTAssertTrue(roster.fetchTargets.isEmpty, "removed 連讀都不讀")
    }

    /// PR7 的「重新允許」：removed → pending，重新走一次核准。
    func testReallowPutsARemovedMemberBackIntoTheApprovalQueue() throws {
        var roster = self.roster([member("_m1", status: MemberRosterStatus.removed)])
        XCTAssertEqual(roster.apply(.reallow, memberId: "_m1", proof: try XCTUnwrap(proof()), at: at(5)),
                       .changed(status: MemberRosterStatus.pending))
        let stored = try XCTUnwrap(roster.member(memberId: "_m1"))
        XCTAssertEqual(stored.status, MemberRosterStatus.pending)
        XCTAssertNil(stored.decidedAt, "重新允許＝還沒決定，卡片要再出現一次")
    }

    /// §3.5「建立者移除成員」：active → removed，而且 `absorbedTag` 一起清掉——
    /// 之後重新核准時必須從頭合併一次，不能因為 tag 還在就永遠跳過他的內容。
    func testRemovingAnActiveMemberClearsTheAbsorbedTag() throws {
        var roster = self.roster([member("_m1", status: MemberRosterStatus.active, absorbedTag: "tag-1")])
        XCTAssertEqual(roster.apply(.remove, memberId: "_m1", proof: try XCTUnwrap(proof()), at: at(5)),
                       .changed(status: MemberRosterStatus.removed))
        XCTAssertNil(try XCTUnwrap(roster.member(memberId: "_m1")).absorbedTag)
    }

    func testDecidingOnSomeoneWhoIsNotOnTheRosterChangesNothing() throws {
        var roster = self.roster([member("_m1", status: MemberRosterStatus.pending)])
        let before = roster
        XCTAssertEqual(roster.apply(.allow, memberId: "_ghost", proof: try XCTUnwrap(proof()), at: at(5)),
                       .unknownMember)
        XCTAssertEqual(roster, before)
        XCTAssertEqual(roster.apply(.allow, memberId: "_m1", proof: try XCTUnwrap(proof()), at: at(5)),
                       .changed(status: MemberRosterStatus.active))
        XCTAssertEqual(roster.apply(.allow, memberId: "_m1", proof: try XCTUnwrap(proof()), at: at(9)),
                       .unchanged(status: MemberRosterStatus.active), "重複按不會一直重寫名單")
    }

    // MARK: - 3. absorbedTag：只給「這一輪真的合併過的 active」（§3.2 步驟 6）

    func testAbsorbedTagOnlyMovesForActiveMembers() throws {
        var roster = self.roster([
            member("_active", status: MemberRosterStatus.active),
            member("_pending", status: MemberRosterStatus.pending),
            member("_removed", status: MemberRosterStatus.removed)
        ])

        XCTAssertTrue(roster.absorbed(memberId: "_active", tag: "tag-A", at: at(3)))
        XCTAssertFalse(roster.absorbed(memberId: "_pending", tag: "tag-P", at: at(3)))
        XCTAssertFalse(roster.absorbed(memberId: "_removed", tag: "tag-R", at: at(3)))

        let active = try XCTUnwrap(roster.member(memberId: "_active"))
        XCTAssertEqual(active.absorbedTag, "tag-A")
        XCTAssertEqual(active.lastMergedAt, at(3))
        XCTAssertEqual(active.lastSeenAt, at(3))
        XCTAssertEqual(roster.absorbedTag(recordName: "family-\(code)-m-_active"), "tag-A",
                       "步驟 3a 的跳過判定要查得到它")
        XCTAssertNil(try XCTUnwrap(roster.member(memberId: "_pending")).absorbedTag)
        XCTAssertNil(try XCTUnwrap(roster.member(memberId: "_removed")).absorbedTag)
    }

    // MARK: - 4. 待讀清單（§3.2 步驟 3a）

    func testFetchTargetsTakeActiveFirstAndCapAtTwenty() {
        var members: [FamilyRosterPayload.Member] = []
        for index in 1...18 {
            members.append(member(String(format: "_a%02d", index), status: MemberRosterStatus.active,
                                  lastSeenAt: at(Double(index))))
        }
        for index in 1...6 {
            members.append(member(String(format: "_p%02d", index), status: MemberRosterStatus.pending,
                                  lastSeenAt: at(Double(index))))
        }
        members.append(member("_removed", status: MemberRosterStatus.removed, lastSeenAt: t0))
        let roster = self.roster(members)

        let targets = roster.fetchTargets
        XCTAssertEqual(targets.count, FamilyRoster.maxFetchTargets)
        XCTAssertFalse(targets.contains("family-\(code)-m-_removed"), "removed 不讀")
        XCTAssertEqual(Array(targets.prefix(18)),
                       (1...18).map { "family-\(code)-m-" + String(format: "_a%02d", $0) },
                       "active 先讀，而且依 lastSeenAt 由舊到新（無參數版本＝舊順序；輪流讀見 fetchTargets(lastAttemptedAt:)）")
        XCTAssertEqual(Array(targets.suffix(2)),
                       ["family-\(code)-m-_p01", "family-\(code)-m-_p02"])
    }

    /// 1.17.3（審查 P3-2，F1）：依「這台上次嘗試讀他的時間」輪流——空字典＝舊順序；active 40 位時，每輪把讀過的記成
    /// 那一輪的時間，兩輪就讀遍；記錄常更新（`lastSeenAt` 最新）的那幾位不會永遠排不進來。pending 仍排在 active 後面。
    func testFetchTargetsRotateByLastAttemptAndCoverFortyActiveInTwoRounds() {
        var members: [FamilyRosterPayload.Member] = []
        for index in 1...40 {
            // 前 30 位記錄很舊（閒置），後 10 位記錄天天更新：只看 lastSeenAt 的話後 10 位永遠讀不到。
            let seen = index <= 30 ? at(Double(index)) : at(10_000 + Double(index))
            members.append(member(String(format: "_a%02d", index), status: MemberRosterStatus.active, lastSeenAt: seen))
        }
        members.append(member("_p01", status: MemberRosterStatus.pending, lastSeenAt: at(1)))
        let roster = self.roster(members)
        XCTAssertEqual(roster.fetchTargets(lastAttemptedAt: [:]), roster.fetchTargets, "空字典＝舊順序")

        var attempted: [String: Date] = [:]
        var covered: Set<String> = []
        for round in 1...2 {
            let targets = roster.fetchTargets(lastAttemptedAt: attempted)
            XCTAssertEqual(targets.count, FamilyRoster.maxFetchTargets)
            XCTAssertFalse(targets.contains("family-\(code)-m-_p01"), "pending 排在 active 後面")
            covered.formUnion(targets)
            for name in targets {
                guard let id = roster.member(recordName: name)?.memberId else { continue }
                attempted[id] = at(100_000 + Double(round))
            }
        }
        let activeNames = Set(members.filter { $0.status == MemberRosterStatus.active }.map(\.recordName))
        XCTAssertEqual(covered, activeNames, "兩輪讀遍 40 位 active")

        // 第三輪：最久沒試過的是第一輪那 20 位（同時間再比 lastSeenAt）。
        let third = roster.fetchTargets(lastAttemptedAt: attempted)
        XCTAssertEqual(third, Array((1...20).map { "family-\(code)-m-" + String(format: "_a%02d", $0) }))
        // 沒試過的新 active 永遠排最前面。
        attempted["_a40"] = nil
        XCTAssertEqual(roster.fetchTargets(lastAttemptedAt: attempted).first, "family-\(code)-m-_a40")
    }

    func testMergeTargetsAreActiveOnlyOldestSeenFirst() {
        let roster = self.roster([
            member("_a2", status: MemberRosterStatus.active, lastSeenAt: at(20)),
            member("_a1", status: MemberRosterStatus.active, lastSeenAt: at(10)),
            member("_p1", status: MemberRosterStatus.pending, lastSeenAt: at(1)),
            member("_r1", status: MemberRosterStatus.removed, lastSeenAt: at(1))
        ])
        XCTAssertEqual(roster.mergeTargets.map(\.memberId), ["_a1", "_a2"])
    }

    // MARK: - 5. 批次讀的逐筆結果（§3.2 步驟 3a）

    func testUnknownItemIsMarkedOnTheRosterWithoutRemovingTheMember() throws {
        var roster = self.roster([member("_m1", status: MemberRosterStatus.active, lastSeenAt: t0)])
        let gone = roster.noteFetch([.missing(recordName: "family-\(code)-m-_m1")],
                                    code: code, me: me, now: at(10))

        XCTAssertEqual(gone.missing, ["family-\(code)-m-_m1"])
        XCTAssertTrue(gone.changed)
        var stored = try XCTUnwrap(roster.member(memberId: "_m1"))
        XCTAssertEqual(stored.missingSince, at(10))
        XCTAssertEqual(stored.status, MemberRosterStatus.active, "名單不刪、狀態不動，由家長決定（§3.5）")
        XCTAssertEqual(stored.lastSeenAt, t0)

        // 再讀一次還是不在：保留第一次的時間。
        _ = roster.noteFetch([.missing(recordName: "family-\(code)-m-_m1")], code: code, me: me, now: at(40))
        XCTAssertEqual(try XCTUnwrap(roster.member(memberId: "_m1")).missingSince, at(10))

        // 記錄回來了（成員重新登入）：標記清掉。
        let back = roster.noteFetch([.found(record("_m1", label: "媽媽的 iPhone", modifiedAt: at(45)))],
                                    code: code, me: me, now: at(50))
        XCTAssertEqual(back.seen, ["_m1"])
        stored = try XCTUnwrap(roster.member(memberId: "_m1"))
        XCTAssertNil(stored.missingSince)
        XCTAssertEqual(stored.lastSeenAt, at(45), "記錄的修改時間（1.17.1 第二輪 M12），不是讀到的時間")
        XCTAssertEqual(stored.label, "媽媽的 iPhone")
    }

    /// 「其他錯誤 ＝ 這位成員這一輪略過」：名單一格都不動（絕不能被誤判成記錄不在，
    /// 那會讓家長以為成員離開了）。
    func testAFailedFetchLeavesThatMemberCompletelyUntouched() throws {
        var roster = self.roster([member("_m1", status: MemberRosterStatus.active, lastSeenAt: t0)])
        let before = roster
        let outcome = roster.noteFetch(
            [.failed(recordName: "family-\(code)-m-_m1", FamilyCloudError(code: .networkFailure))],
            code: code, me: me, now: at(10))

        XCTAssertEqual(outcome.skipped, ["family-\(code)-m-_m1"])
        XCTAssertEqual(outcome.missing, [])
        XCTAssertFalse(outcome.changed)
        XCTAssertEqual(roster, before)
    }

    /// 批次讀回來的記錄也要過三者一致（F10）：不過的整筆忽略，`lastSeenAt` 不動。
    func testFetchedRecordsAreIdentityCheckedToo() throws {
        var roster = self.roster([member("_m1", status: MemberRosterStatus.active, lastSeenAt: t0)])
        var forged = record("_m1")
        forged.creatorUserRecordName = "_squatter"
        let outcome = roster.noteFetch([.found(forged)], code: code, me: me, now: at(10))

        XCTAssertEqual(outcome.ignored, 1)
        XCTAssertEqual(outcome.seen, [])
        XCTAssertEqual(try XCTUnwrap(roster.member(memberId: "_m1")).lastSeenAt, t0)
    }

    // MARK: - 6. 久未同步（§3.5）與 §4.6 的名單重建

    func testStaleMembersAreTheOnesGoneOrUnseenForThirtyDays() throws {
        var roster = self.roster([
            member("_fresh", status: MemberRosterStatus.active, lastSeenAt: at(0)),
            member("_old", status: MemberRosterStatus.active, lastSeenAt: t0.addingTimeInterval(-31 * 86_400)),
            member("_removed", status: MemberRosterStatus.removed, lastSeenAt: t0.addingTimeInterval(-99 * 86_400))
        ])
        _ = roster.noteFetch([.missing(recordName: "family-\(code)-m-_fresh")], code: code, me: me, now: at(1))

        let stale = Set(roster.staleMembers(now: t0).map(\.memberId))
        XCTAssertEqual(stale, ["_fresh", "_old"], "記錄已不在、或超過 30 天沒看到；removed 不算")
    }

    /// 1.17.1 第二輪（M12）：讀得到記錄、但記錄本身 70 天沒更新的成員——以前 lastSeenAt 記讀到的 now，
    /// 「久未同步」與 60 天 `.staleContent` 永遠不會出現；現在記記錄的修改時間，兩者都標得出來。
    func testAReadableButLongUntouchedRecordShowsAsStaleContent() throws {
        let now = t0
        var roster = self.roster([
            member("_quiet", status: MemberRosterStatus.active, lastSeenAt: now.addingTimeInterval(-86_400)),
            member("_busy", status: MemberRosterStatus.active, lastSeenAt: now.addingTimeInterval(-86_400)),
            member("_waiting", status: MemberRosterStatus.pending, lastSeenAt: now.addingTimeInterval(-99 * 86_400)),
        ])
        _ = roster.noteFetch([.found(record("_quiet", modifiedAt: now.addingTimeInterval(-70 * 86_400))),
                              .found(record("_busy", modifiedAt: now.addingTimeInterval(-3_600)))],
                             code: code, me: me, now: now)

        XCTAssertEqual(try XCTUnwrap(roster.member(memberId: "_quiet")).lastSeenAt, now.addingTimeInterval(-70 * 86_400))
        XCTAssertEqual(Set(roster.staleMembers(now: now).map(\.memberId)), ["_quiet", "_waiting"],
                       "久未同步照舊含 pending（30 天）")
        XCTAssertEqual(roster.staleContentMembers(now: now).map(\.memberId), ["_quiet"],
                       "超過 60 天的 active：合併關卡只收星星、不合併內容（.staleContent），家庭成員頁要標出來；pending 不算")
        XCTAssertEqual(MemberMergeGate.contentStaleDays, 60)
    }

    /// 1.17.1 第二輪（M12）：建立者路線的名單更新（sighted／absorbed）一樣記記錄的修改時間。
    func testPlannerRosterUsesTheRecordModificationDate() throws {
        var roster = self.roster([member("_m1", status: MemberRosterStatus.active, lastSeenAt: t0)])
        XCTAssertTrue(roster.absorbed(memberId: "_m1", tag: "tag-2", at: at(90), seenAt: at(80)))
        let stored = try XCTUnwrap(roster.member(memberId: "_m1"))
        XCTAssertEqual(stored.lastSeenAt, at(80), "記錄的修改時間")
        XCTAssertEqual(stored.lastMergedAt, at(90), "合併時間照舊是這一輪")
        XCTAssertTrue(roster.absorbed(memberId: "_m1", tag: "tag-3", at: at(100)))
        XCTAssertEqual(try XCTUnwrap(roster.member(memberId: "_m1")).lastSeenAt, at(100), "沒給修改時間就退回 now")
    }

    func testExtrasRebuildSendsEveryoneBackToPending() throws {
        var roster = self.roster([
            member("_a1", status: MemberRosterStatus.active, lastSeenAt: at(1), absorbedTag: "tag-1"),
            member("_p1", status: MemberRosterStatus.pending, absorbedTag: "tag-2"),
            member("_r1", status: MemberRosterStatus.removed)
        ])
        let changed = roster.resetAllToPending()

        XCTAssertEqual(changed, 2, "active 與 removed 各降一位；本來就 pending 的不算")
        XCTAssertTrue(roster.members.allSatisfy { $0.status == MemberRosterStatus.pending })
        XCTAssertTrue(roster.members.allSatisfy { $0.absorbedTag == nil },
                      "舊 tag 對應的是被重建掉的那一份 ext，留著會讓內容被永久跳過")
        XCTAssertEqual(try XCTUnwrap(roster.member(memberId: "_a1")).lastSeenAt, at(1),
                       "「他還在不在」是事實，不隨重建消失")
    }

    // MARK: - 7. 新欄位的相容性（§2.3 extRosterJSON）

    func testTheTwoNewOptionalFieldsSurviveTheExtRoundTripAndOldPayloadsDecodeToNil() throws {
        var extras = FamilyRecordExtras()
        var withTimes = member("_m1", status: MemberRosterStatus.active, lastSeenAt: at(5))
        withTimes.missingSince = at(9)
        extras.roster = FamilyRosterPayload(members: [withTimes])

        var record = FamilyRecordDTO(recordName: "family-\(code)")
        record.ext = extras.encodedFields()
        let (decoded, issues) = FamilyRecordExtras.decode(from: record)
        XCTAssertEqual(issues, [])
        XCTAssertEqual(decoded.roster, extras.roster)

        // 1.17 較早的 payload（沒有這兩個 key）：解出 nil，不丟錯。
        let legacy = Data("""
        {"v":1,"members":[{"memberId":"_m1","recordName":"family-\(code)-m-_m1",\
        "status":"active","firstSeenAt":"2023-11-14T22:13:20Z"}]}
        """.utf8)
        let old = try JSONDecoder.snapshotDecoder.decode(FamilyRosterPayload.self, from: legacy)
        XCTAssertNil(old.members.first?.lastSeenAt)
        XCTAssertNil(old.members.first?.missingSince)
    }

    // MARK: - 8. 發現查詢的節流（§3.4：三種時機、10 分鐘）

    private func makeDefaults(_ name: String = "FamilyRosterTests") -> UserDefaults {
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    func testDiscoveryRunsAtMostOncePerTenMinutes() {
        let defaults = makeDefaults()
        XCTAssertTrue(MemberDiscoveryThrottle.shouldQuery(code: code, trigger: .syncRound, now: t0, in: defaults),
                      "從來沒查過：第一輪就查")

        MemberDiscoveryThrottle.noteSuccess(code: code, outcome: FamilyRoster.DiscoveryOutcome(),
                                            now: t0, in: defaults)
        XCTAssertFalse(MemberDiscoveryThrottle.shouldQuery(code: code, trigger: .syncRound,
                                                           now: t0.addingTimeInterval(599), in: defaults))
        XCTAssertTrue(MemberDiscoveryThrottle.shouldQuery(code: code, trigger: .syncRound,
                                                          now: t0.addingTimeInterval(600), in: defaults))
        XCTAssertTrue(MemberDiscoveryThrottle.shouldQuery(code: code, trigger: .syncRound,
                                                          now: t0.addingTimeInterval(-3600), in: defaults),
                      "時鐘往回調：寧可多查一次，也不要再也查不到新成員")
    }

    func testManualSyncAndTheMemberScreenAlwaysQuery() {
        let defaults = makeDefaults()
        MemberDiscoveryThrottle.noteSuccess(code: code, outcome: FamilyRoster.DiscoveryOutcome(),
                                            now: t0, in: defaults)
        for trigger in [MemberDiscoveryThrottle.Trigger.manualSync, .memberScreen] {
            XCTAssertTrue(MemberDiscoveryThrottle.shouldQuery(code: code, trigger: trigger,
                                                              now: t0.addingTimeInterval(1), in: defaults),
                          "§3.4 的另外兩種時機不受 10 分鐘限制：\(trigger)")
        }
    }

    /// 查詢失敗不更新計時：索引沒部署（F9）時不會變成每 10 分鐘安靜地失敗一次。
    func testAFailedQueryDoesNotStartTheClock() {
        let defaults = makeDefaults()
        MemberDiscoveryThrottle.noteFailure(code: code, reason: "no-index", in: defaults)
        XCTAssertTrue(MemberDiscoveryThrottle.shouldQuery(code: code, trigger: .syncRound,
                                                          now: t0.addingTimeInterval(1), in: defaults))
        XCTAssertEqual(MemberDiscoveryThrottle.load(code: code, in: defaults).lastFailure, "no-index")
        XCTAssertNil(MemberDiscoveryThrottle.load(code: code, in: defaults).lastQueryAt)
    }

    func testThrottleIsKeyedByFamilyCodeSoJoiningAnotherFamilyStartsFresh() {
        let defaults = makeDefaults()
        MemberDiscoveryThrottle.noteSuccess(code: code, outcome: FamilyRoster.DiscoveryOutcome(),
                                            now: t0, in: defaults)
        XCTAssertFalse(MemberDiscoveryThrottle.shouldQuery(code: code, trigger: .syncRound,
                                                           now: t0.addingTimeInterval(60), in: defaults))
        XCTAssertTrue(MemberDiscoveryThrottle.shouldQuery(code: "OTHERCODE1", trigger: .syncRound,
                                                          now: t0.addingTimeInterval(60), in: defaults))
    }

    /// 「代碼可能外流」的提示：查詢被截斷之後留著給 PR7 顯示。
    func testOverflowIsRememberedForTheNotice() {
        let defaults = makeDefaults()
        var outcome = FamilyRoster.DiscoveryOutcome()
        outcome.overflow = true
        outcome.unknownCount = 20
        MemberDiscoveryThrottle.noteSuccess(code: code, outcome: outcome, now: t0, in: defaults)

        let state = MemberDiscoveryThrottle.load(code: code, in: defaults)
        XCTAssertEqual(state.lastOverflowAt, t0)
        XCTAssertEqual(state.lastUnknownCount, 20)
        XCTAssertTrue(MemberDiscoveryThrottle.codeMayHaveLeaked(code: code, now: t0.addingTimeInterval(86_400),
                                                                in: defaults))
        XCTAssertFalse(MemberDiscoveryThrottle.codeMayHaveLeaked(code: code,
                                                                 now: t0.addingTimeInterval(8 * 86_400),
                                                                 in: defaults))
        MemberDiscoveryThrottle.clear(code: code, in: defaults)
        XCTAssertNil(MemberDiscoveryThrottle.load(code: code, in: defaults).lastOverflowAt)
    }
}
