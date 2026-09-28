import XCTest
@testable import KidHabitTracker

/// 1.17 第 3 個 PR：角色分流（規格 §2.2）。
///
/// 這個檔案存在的唯一理由是第一支測試：**開關關閉時，27 種組合一律 `.legacy`**。
/// 那就是「開關關閉時完全不走新路徑」的機器可驗證證明——不是靠讀程式碼相信，
/// 是靠窮舉。
final class FamilySyncRouteTests: XCTestCase {

    private let me = "_me"
    private let other = "_someone_else"

    /// {nil, 自己, 別人} 三選一，三個參數共 27 組。
    private var identities: [String?] { [nil, me, other] }

    // MARK: - 鐵則

    func testSwitchOffAlwaysMeansLegacyForAllTwentySevenCombinations() {
        var combinations = 0
        for pinned in identities {
            for recordCreator in identities {
                for who in identities {
                    combinations += 1
                    let route = FamilySyncRoute.decide(
                        effectiveOn: false,
                        pinnedCreator: pinned,
                        recordCreatorResolved: recordCreator,
                        me: who
                    )
                    XCTAssertEqual(route, .legacy,
                                   "pinned=\(pinned ?? "nil") creator=\(recordCreator ?? "nil") me=\(who ?? "nil")")
                    XCTAssertFalse(route.usesMemberSyncPaths)
                }
            }
        }
        XCTAssertEqual(combinations, 27, "窮舉必須真的跑滿 27 組")
    }

    /// 空字串和 nil 一樣不算身分（UserDefaults 讀回空字串是真的會發生的）。
    func testEmptyStringsAreNotIdentities() {
        XCTAssertEqual(
            FamilySyncRoute.decide(effectiveOn: true, pinnedCreator: me, recordCreatorResolved: me, me: ""),
            .waitingForIdentity
        )
        XCTAssertEqual(
            FamilySyncRoute.decide(effectiveOn: true, pinnedCreator: "", recordCreatorResolved: me, me: me),
            .waitingForPin
        )
    }

    // MARK: - 開關打開時的四種組合＋兩種等待

    func testSwitchOnRoutes() {
        // 拿不到自己的 userRecordName → 這一輪什麼都不寫。
        for pinned in identities {
            for recordCreator in identities {
                XCTAssertEqual(
                    FamilySyncRoute.decide(effectiveOn: true, pinnedCreator: pinned,
                                           recordCreatorResolved: recordCreator, me: nil),
                    .waitingForIdentity
                )
            }
        }
        // 還沒釘住建立者 → 先讀一次 family-<code> 由 pinCreator 釘住。
        for recordCreator in identities {
            XCTAssertEqual(
                FamilySyncRoute.decide(effectiveOn: true, pinnedCreator: nil,
                                       recordCreatorResolved: recordCreator, me: me),
                .waitingForPin
            )
        }
        // 釘住的是自己，記錄的建立者也是自己 → 建立者路線。
        XCTAssertEqual(
            FamilySyncRoute.decide(effectiveOn: true, pinnedCreator: me, recordCreatorResolved: me, me: me),
            .creator
        )
        // 釘住的是別人，記錄的建立者也是別人 → 成員路線。
        XCTAssertEqual(
            FamilySyncRoute.decide(effectiveOn: true, pinnedCreator: other, recordCreatorResolved: other, me: me),
            .member
        )
        // 釘住的是自己，但記錄現在的建立者是別人（記錄被重建過）→ 停止雙向。
        XCTAssertEqual(
            FamilySyncRoute.decide(effectiveOn: true, pinnedCreator: me, recordCreatorResolved: other, me: me),
            .haltedPinMismatch
        )
        // 釘住的是別人，但記錄現在的建立者是自己 → 一樣停止雙向。
        XCTAssertEqual(
            FamilySyncRoute.decide(effectiveOn: true, pinnedCreator: other, recordCreatorResolved: me, me: me),
            .haltedPinMismatch
        )
        // 記錄的建立者欄位拿不到（解析不出實名）：釘住的是自己 → 不一致，停止雙向；
        // 釘住的是別人 → 成員路線（成員本來就常常解不出建立者實名）。
        XCTAssertEqual(
            FamilySyncRoute.decide(effectiveOn: true, pinnedCreator: me, recordCreatorResolved: nil, me: me),
            .haltedPinMismatch
        )
        XCTAssertEqual(
            FamilySyncRoute.decide(effectiveOn: true, pinnedCreator: other, recordCreatorResolved: nil, me: me),
            .member
        )
    }

    /// 同一個 Apple ID 的第二台裝置用代碼加入：`familyRole` 是 member，但釘住的建立者
    /// 是自己、記錄的建立者也是自己 → 走**建立者路線**。9/19 事故就是這種組合，
    /// 所以一律看釘住的建立者，不看 familyRole。
    func testSecondDeviceOfTheSameAppleIDTakesTheCreatorRoute() {
        let route = FamilySyncRoute.decide(effectiveOn: true, pinnedCreator: me,
                                           recordCreatorResolved: me, me: me)
        XCTAssertEqual(route, .creator)
        XCTAssertTrue(route.usesMemberSyncPaths)
    }

    /// 只有建立者與成員兩條路線會走 1.17 的新路徑；三種「停下來」的狀態都不會。
    func testOnlyCreatorAndMemberUseTheNewPaths() {
        XCTAssertFalse(FamilySyncRoute.legacy.usesMemberSyncPaths)
        XCTAssertFalse(FamilySyncRoute.waitingForIdentity.usesMemberSyncPaths)
        XCTAssertFalse(FamilySyncRoute.waitingForPin.usesMemberSyncPaths)
        XCTAssertFalse(FamilySyncRoute.haltedPinMismatch.usesMemberSyncPaths)
        XCTAssertTrue(FamilySyncRoute.creator.usesMemberSyncPaths)
        XCTAssertTrue(FamilySyncRoute.member.usesMemberSyncPaths)
    }

    // MARK: - 成員等建立家庭的那支手機寫出開關（規格 §8「1.16 建立者＋1.17 成員、開關開」）

    private let switchOn = ExtSyncState(on: true, generation: 1,
                                        decidedAt: Date(timeIntervalSince1970: 1_700_000_000))
    private let switchOff = ExtSyncState(on: false, generation: 1,
                                         decidedAt: Date(timeIntervalSince1970: 1_700_000_000))

    /// 開關從沒開過的家庭：這一輪沒有要寫的開關（AppConfig 是關、讀不到、過期、這台低於 minBuild）或要寫的是
    /// 「關」——27 種身分組合一律不提示。「開關關閉時行為和 1.16 相同」在這個提示上的窮舉證明。
    func testMemberNeverWaitsForTheCreatorWhenTheSwitchWasNeverTurnedOn() {
        var combinations = 0
        for stateWrite in [nil, switchOff] {
            for pinned in identities {
                for recordCreator in identities {
                    for who in identities {
                        combinations += 1
                        XCTAssertFalse(FamilySyncRoute.memberAwaitsCreatorSwitchOn(
                            effectiveOn: false, recordSyncState: nil, stateWrite: stateWrite,
                            pinnedCreator: pinned, recordCreatorResolved: recordCreator, me: who),
                                       "write=\(String(describing: stateWrite?.on)) pinned=\(pinned ?? "nil") creator=\(recordCreator ?? "nil") me=\(who ?? "nil")")
                    }
                }
            }
        }
        XCTAssertEqual(combinations, 54)
    }

    /// 開關由 AppConfig 打開、記錄上還沒有 extSyncState：只有照身分會走成員路線的那一種才提示
    /// （成員常常解不出建立者實名，記錄的建立者是 nil 也算成員）。
    func testMemberWaitsForTheCreatorOnlyWhenItWouldTakeTheMemberRoute() {
        func awaits(pinned: String?, recordCreator: String?, me who: String?) -> Bool {
            FamilySyncRoute.memberAwaitsCreatorSwitchOn(
                effectiveOn: false, recordSyncState: nil, stateWrite: switchOn,
                pinnedCreator: pinned, recordCreatorResolved: recordCreator, me: who)
        }
        XCTAssertTrue(awaits(pinned: other, recordCreator: other, me: me), "用代碼加入的另一個 Apple ID")
        XCTAssertTrue(awaits(pinned: other, recordCreator: nil, me: me), "解不出建立者實名的成員")
        XCTAssertFalse(awaits(pinned: me, recordCreator: me, me: me),
                       "建立家庭的 Apple ID（含同一個 Apple ID 的第二台）自己會寫開關，不是在等別人")
        XCTAssertFalse(awaits(pinned: me, recordCreator: other, me: me), "釘選不符：有自己的提示")
        XCTAssertFalse(awaits(pinned: other, recordCreator: me, me: me), "釘選不符：有自己的提示")
        XCTAssertFalse(awaits(pinned: nil, recordCreator: other, me: me), "還沒釘住：不知道是不是成員")
        XCTAssertFalse(awaits(pinned: other, recordCreator: other, me: nil), "拿不到身分：不知道是不是成員")
        XCTAssertFalse(awaits(pinned: other, recordCreator: other, me: ""), "空字串不算身分")
    }

    /// 建立者已經寫過開關（開或關）、或這台已經有效開啟：不是這個提示該管的（成員路線與「暫停中」各有自己的狀態）。
    func testMemberDoesNotWaitOnceTheRecordCarriesTheSwitch() {
        for recordState in [switchOn, switchOff] {
            XCTAssertFalse(FamilySyncRoute.memberAwaitsCreatorSwitchOn(
                effectiveOn: false, recordSyncState: recordState, stateWrite: switchOn,
                pinnedCreator: other, recordCreatorResolved: other, me: me), "記錄上 on=\(recordState.on)")
        }
        XCTAssertFalse(FamilySyncRoute.memberAwaitsCreatorSwitchOn(
            effectiveOn: true, recordSyncState: nil, stateWrite: switchOn,
            pinnedCreator: other, recordCreatorResolved: other, me: me),
                       "已經有效開啟（例如覆寫＝開）：成員路線自己判斷要不要等")
    }

    /// 診斷 log 的代號不可以帶 Apple ID 或家庭代碼。
    func testDiagnosticNamesCarryNoIdentifiers() {
        let names = [FamilySyncRoute.legacy, .creator, .member, .haltedPinMismatch,
                     .waitingForIdentity, .waitingForPin].map(\.diagnosticName)
        XCTAssertEqual(Set(names).count, 6, "六種路線要有六個不同的代號")
        for name in names {
            XCTAssertFalse(name.contains("_"), name)
        }
    }
}
