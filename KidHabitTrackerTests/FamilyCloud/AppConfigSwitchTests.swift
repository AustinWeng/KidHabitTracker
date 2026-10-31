import CloudKit
import StoreKit
import XCTest
@testable import KidHabitTracker

/// 1.17 第 3 個 PR：遠端開關（規格 §7、§11.1 的 `AppConfigSwitch` 那一列）。
///
/// 三個重點：
/// 1. **三層驗證**：`__defaultOwner__` 要先解析；冒名的記錄「當作不存在」——
///    不能拿來開，**也不能拿來關**（這一條有專門的測試）。
/// 2. **fail-closed**：拿不到自己的 userRecordName、讀不到記錄、schema 還沒部署，
///    一律不是「可信的開關」。
/// 3. **kill switch**：任何一台讀到驗證通過的 `memberSyncEnabled=0` 就立刻關閉。
final class AppConfigSwitchTests: XCTestCase {

    private let austin = AppConfigSwitch.trustedOwnerRecordName
    private let stranger = "_0544601fc739392b1e7796165fef0e3f"   // 階段 0 的第二個 Apple ID
    private let defaultOwner = CKCurrentUserDefaultName           // "__defaultOwner__"

    private func on(_ generation: Int64 = 1, _ date: Date = .now) -> ExtSyncState {
        ExtSyncState(on: true, generation: generation, decidedAt: date)
    }

    private func config(enabled: Bool = true, minBuild: Int64 = 0, generation: Int64 = 1) -> AppConfigDTO {
        AppConfigDTO(memberSyncEnabled: enabled, generation: generation, minBuild: minBuild,
                     heldChildDeletionHours: 24, note: nil,
                     updatedAt: Date(timeIntervalSince1970: 1_700_000_000),
                     creatorUserRecordName: austin, lastModifiedUserRecordName: austin)
    }

    // MARK: - 1. 三層驗證（§7.2）

    /// Austin 自己的裝置讀自己建的記錄時，伺服器回的是 `__defaultOwner__`。
    func testDefaultOwnerOnAustinsOwnDeviceIsTrusted() {
        XCTAssertEqual(
            AppConfigSwitch.verify(creator: defaultOwner, lastModifier: defaultOwner, currentUserRecordName: austin),
            .trusted
        )
    }

    /// `__defaultOwner__` ＋ 拿不到這台的 userRecordName → fail-closed。
    func testDefaultOwnerWithoutIdentityIsUnverifiable() {
        XCTAssertEqual(
            AppConfigSwitch.verify(creator: defaultOwner, lastModifier: defaultOwner, currentUserRecordName: nil),
            .unverifiable
        )
    }

    /// 別人的裝置讀 Austin 建的記錄：伺服器回實名，直接比對。
    func testRealNameCreatorIsTrustedOnAnyDevice() {
        XCTAssertEqual(
            AppConfigSwitch.verify(creator: austin, lastModifier: austin, currentUserRecordName: stranger),
            .trusted
        )
    }

    func testImpostorCreatorIsRejected() {
        let verdict = AppConfigSwitch.verify(creator: stranger, lastModifier: stranger, currentUserRecordName: stranger)
        guard case .impostor(let reason) = verdict else { return XCTFail("應該是 impostor，實際是 \(verdict)") }
        XCTAssertTrue(reason.contains("建立者"))
        XCTAssertFalse(reason.contains(stranger), "診斷訊息不印完整的 userRecordName")
    }

    /// 第 3 層：建立者是 Austin，但最後修改者換人（理論上 `_creator`＝Write 擋得住，
    /// 這是多一道保險）。
    func testImpostorLastModifierIsRejected() {
        let verdict = AppConfigSwitch.verify(creator: austin, lastModifier: stranger, currentUserRecordName: stranger)
        guard case .impostor(let reason) = verdict else { return XCTFail("應該是 impostor，實際是 \(verdict)") }
        XCTAssertTrue(reason.contains("最後修改者"))
    }

    func testMissingIdentityFieldsFailClosed() {
        guard case .impostor = AppConfigSwitch.verify(creator: nil, lastModifier: austin, currentUserRecordName: austin) else {
            return XCTFail("沒有建立者欄位＝當作不存在")
        }
        guard case .impostor = AppConfigSwitch.verify(creator: "", lastModifier: austin, currentUserRecordName: austin) else {
            return XCTFail("空的建立者欄位＝當作不存在")
        }
        XCTAssertEqual(
            AppConfigSwitch.verify(creator: austin, lastModifier: nil, currentUserRecordName: austin),
            .unverifiable
        )
        XCTAssertEqual(
            AppConfigSwitch.verify(creator: austin, lastModifier: defaultOwner, currentUserRecordName: nil),
            .unverifiable
        )
    }

    // MARK: - 2. effectiveOn（§7.3）

    func testKillSwitchTurnsItOffImmediately() {
        XCTAssertFalse(AppConfigSwitch.effectiveOn(
            extSyncState: on(), verifiedConfig: config(enabled: false), isFresh: true,
            lastKnownMinBuild: nil, thisBuild: 10, debugOverride: nil
        ), "任何一台讀到驗證通過的 memberSyncEnabled=0 就立刻關，不等建立者")
    }

    /// 快取過期的「關閉」不是 kill switch：照 extSyncState 走（§7.3「讀取失敗 → 沿用」）。
    func testStaleKillSwitchDoesNotTurnItOff() {
        XCTAssertTrue(AppConfigSwitch.effectiveOn(
            extSyncState: on(), verifiedConfig: config(enabled: false), isFresh: false,
            lastKnownMinBuild: nil, thisBuild: 10, debugOverride: nil
        ))
    }

    /// **冒名的記錄不能拿來關，也不能拿來開。** 呼叫端的做法是「驗證不通過就傳 nil」，
    /// 這支測試把那個約定固定下來：同一筆 `memberSyncEnabled=0`，驗證通過就關得掉，
    /// 驗證不通過（傳 nil）就關不掉。
    func testAnImpostorRecordCanNeitherOpenNorClose() {
        // 關不掉：extSyncState 是 on，冒名的 0 沒有效力。
        XCTAssertTrue(AppConfigSwitch.effectiveOn(
            extSyncState: on(), verifiedConfig: nil, isFresh: true,
            lastKnownMinBuild: nil, thisBuild: 10, debugOverride: nil
        ))
        // 開不了：extSyncState 不是 on，冒名的 1 也沒有效力。
        XCTAssertFalse(AppConfigSwitch.effectiveOn(
            extSyncState: ExtSyncState(on: false, generation: 1, decidedAt: .now),
            verifiedConfig: nil, isFresh: true,
            lastKnownMinBuild: nil, thisBuild: 10, debugOverride: nil
        ))
    }

    /// 成員不會因為自己讀到 AppConfig=1 就自行開啟，一定要等建立者寫 extSyncState.on。
    func testMemberDoesNotOpenItselfFromAppConfigAlone() {
        XCTAssertFalse(AppConfigSwitch.effectiveOn(
            extSyncState: nil, verifiedConfig: config(enabled: true), isFresh: true,
            lastKnownMinBuild: nil, thisBuild: 10, debugOverride: nil
        ))
        XCTAssertFalse(AppConfigSwitch.effectiveOn(
            extSyncState: ExtSyncState(on: false, generation: 2, decidedAt: .now),
            verifiedConfig: config(enabled: true), isFresh: true,
            lastKnownMinBuild: nil, thisBuild: 10, debugOverride: nil
        ))
    }

    func testMinBuild() {
        // 低於 minBuild 的 build 一律關閉。
        XCTAssertFalse(AppConfigSwitch.effectiveOn(
            extSyncState: on(), verifiedConfig: config(minBuild: 42), isFresh: true,
            lastKnownMinBuild: nil, thisBuild: 41, debugOverride: nil
        ))
        XCTAssertTrue(AppConfigSwitch.effectiveOn(
            extSyncState: on(), verifiedConfig: config(minBuild: 42), isFresh: true,
            lastKnownMinBuild: nil, thisBuild: 42, debugOverride: nil
        ))
        // 這一輪讀不到 AppConfig，但以前讀成功過：用上次記得的 minBuild（可以過期）。
        XCTAssertFalse(AppConfigSwitch.effectiveOn(
            extSyncState: on(), verifiedConfig: nil, isFresh: false,
            lastKnownMinBuild: 42, thisBuild: 41, debugOverride: nil
        ))
        // 從來沒讀成功過 → 不做 minBuild 檢查（§5.2 標記的判讀）。
        XCTAssertTrue(AppConfigSwitch.effectiveOn(
            extSyncState: on(), verifiedConfig: nil, isFresh: false,
            lastKnownMinBuild: nil, thisBuild: 0, debugOverride: nil
        ))
    }

    /// 1.17.1 第二輪 F14：一次都沒讀完過 AppConfig（快取是 nil）→ 當關閉，不再用 `?? 0` 放行。
    /// 讀完但驗證不通過（冒名／unverifiable）仍是原本的判讀（冒名的記錄不能拿來關）。
    func testNeverReadAppConfigIsTreatedAsOff() {
        XCTAssertFalse(AppConfigSwitch.effectiveOn(
            extSyncState: on(), verifiedConfig: nil, isFresh: false,
            lastKnownMinBuild: nil, thisBuild: 0, debugOverride: nil, appConfigEverRead: false
        ), "沒讀過就不知道 minBuild：低於 minBuild 的 build 第一輪不可以走雙向路線")
        XCTAssertTrue(AppConfigSwitch.effectiveOn(
            extSyncState: on(), verifiedConfig: nil, isFresh: true,
            lastKnownMinBuild: nil, thisBuild: 0, debugOverride: nil, appConfigEverRead: true
        ), "讀完了、只是沒有可信的值：沿用判讀")
        XCTAssertTrue(AppConfigSwitch.effectiveOn(
            extSyncState: nil, verifiedConfig: nil, isFresh: false,
            lastKnownMinBuild: nil, thisBuild: 0, debugOverride: true, appConfigEverRead: false
        ), "本機除錯覆寫仍然最優先")
    }

    func testNeedsAppConfigReadBeforeRoutingOnlyWhenTheRecordIsOnAndThereIsNoCache() {
        let cache = AppConfigCache(config: nil, verdict: AppConfigSwitch.Verdict.unverifiable.storageValue,
                                   fetchedAt: .now)
        XCTAssertTrue(AppConfigSwitch.needsAppConfigReadBeforeRouting(
            extSyncState: on(), cache: nil, hasDebugOverride: false))
        XCTAssertFalse(AppConfigSwitch.needsAppConfigReadBeforeRouting(
            extSyncState: on(), cache: cache, hasDebugOverride: false), "讀過（不論結果）就不再補讀")
        XCTAssertFalse(AppConfigSwitch.needsAppConfigReadBeforeRouting(
            extSyncState: nil, cache: nil, hasDebugOverride: false), "開關從沒開過的家庭：一次都不多讀（1.16 序列）")
        XCTAssertFalse(AppConfigSwitch.needsAppConfigReadBeforeRouting(
            extSyncState: ExtSyncState(on: false, generation: 1, decidedAt: .now), cache: nil,
            hasDebugOverride: false), "關閉中的家庭：本來就是關，不必讀")
        XCTAssertFalse(AppConfigSwitch.needsAppConfigReadBeforeRouting(
            extSyncState: on(), cache: nil, hasDebugOverride: true), "有覆寫：由覆寫決定")
    }

    func testDebugOverrideWinsBothWays() {
        XCTAssertTrue(AppConfigSwitch.effectiveOn(
            extSyncState: nil, verifiedConfig: config(enabled: false), isFresh: true,
            lastKnownMinBuild: 999, thisBuild: 1, debugOverride: true
        ))
        XCTAssertFalse(AppConfigSwitch.effectiveOn(
            extSyncState: on(), verifiedConfig: config(enabled: true), isFresh: true,
            lastKnownMinBuild: nil, thisBuild: 10, debugOverride: false
        ))
    }

    func testBuildParsing() {
        XCTAssertEqual(AppConfigSwitch.build(from: "42"), 42)
        XCTAssertEqual(AppConfigSwitch.build(from: " 42 "), 42)
        XCTAssertEqual(AppConfigSwitch.build(from: "1.16.0"), 0, "解析不出來＝0＝只要 minBuild>0 就關閉")
        XCTAssertEqual(AppConfigSwitch.build(from: nil), 0)
    }

    // MARK: - 3. 本機除錯覆寫的閘門（§7.3 最後一列）

    func testDebugOverrideGateTruthTable() {
        let environments: [AppStore.Environment?] = [nil, .production, .sandbox, .xcode]
        let names: [String?] = [nil, austin, stranger, "_nobody"]
        for environment in environments {
            for name in names {
                let expected = (environment == .sandbox || environment == .xcode)
                    && (name == austin || name == stranger)
                XCTAssertEqual(
                    DebugSwitchOverride.isAvailable(environment: environment, userRecordName: name),
                    expected,
                    "environment=\(environment?.rawValue ?? "nil") name=\(name ?? "nil")"
                )
            }
        }
    }

    /// App Store（production）即使是 Austin 的帳號也不給覆寫——TestFlight 與 App Store
    /// 共用同一個 Release 執行檔，只能靠執行期的 environment 區分。
    func testProductionNeverAllowsTheOverrideEvenForAustin() {
        XCTAssertFalse(DebugSwitchOverride.isAvailable(environment: .production, userRecordName: austin))
    }

    func testStoredOverrideIsGatedByTheAllowList() {
        let defaults = UserDefaults(suiteName: "AppConfigSwitchTests.override")!
        defaults.removePersistentDomain(forName: "AppConfigSwitchTests.override")
        defer { defaults.removePersistentDomain(forName: "AppConfigSwitchTests.override") }

        XCTAssertNil(DebugSwitchOverride.stored(environment: .sandbox, userRecordName: austin, in: defaults))
        DebugSwitchOverride.setStored(true, in: defaults)
        XCTAssertEqual(DebugSwitchOverride.stored(environment: .sandbox, userRecordName: austin, in: defaults), true)
        XCTAssertEqual(DebugSwitchOverride.stored(environment: .xcode, userRecordName: austin, in: defaults), true)
        XCTAssertNil(DebugSwitchOverride.stored(environment: .sandbox, userRecordName: "_nobody", in: defaults),
                     "換了 Apple ID 之後舊的覆寫值自動失效")
        XCTAssertNil(DebugSwitchOverride.stored(environment: .sandbox, userRecordName: nil, in: defaults))
        DebugSwitchOverride.setStored(nil, in: defaults)
        XCTAssertNil(DebugSwitchOverride.stored(environment: .sandbox, userRecordName: austin, in: defaults))
    }

    /// S1：讀取端自己就要擋住環境。只檢查允許名單的話，App Store 版上 Austin 的帳號
    /// 只要 UserDefaults 裡有值就會被讀出來——那是唯一能區分 TestFlight 與 App Store 的閘門，
    /// 不可以留給呼叫端。
    func testStoredOverrideIsAlsoGatedByTheEnvironment() {
        let defaults = UserDefaults(suiteName: "AppConfigSwitchTests.overrideEnv")!
        defaults.removePersistentDomain(forName: "AppConfigSwitchTests.overrideEnv")
        defer { defaults.removePersistentDomain(forName: "AppConfigSwitchTests.overrideEnv") }

        DebugSwitchOverride.setStored(true, in: defaults)
        XCTAssertNil(DebugSwitchOverride.stored(environment: .production, userRecordName: austin, in: defaults),
                     "App Store（production）版永遠不給覆寫，即使是 Austin 的帳號")
        XCTAssertNil(DebugSwitchOverride.stored(environment: nil, userRecordName: austin, in: defaults),
                     "拿不到 environment＝不可用（fail-closed）")
        XCTAssertEqual(DebugSwitchOverride.stored(environment: .sandbox, userRecordName: austin, in: defaults), true,
                       "TestFlight（sandbox）＋允許名單才放行")
    }

    // MARK: - 4. 快取（§2.6）

    func testCacheRoundTripAndFreshness() throws {
        let defaults = UserDefaults(suiteName: "AppConfigSwitchTests.cache")!
        defaults.removePersistentDomain(forName: "AppConfigSwitchTests.cache")
        defer { defaults.removePersistentDomain(forName: "AppConfigSwitchTests.cache") }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let cache = AppConfigCache(config: config(minBuild: 7), verdict: "trusted", fetchedAt: now,
                                   lastKnownMinBuild: 7, lastKnownGeneration: 1)
        cache.save(to: defaults)
        let loaded = try XCTUnwrap(AppConfigCache.load(from: defaults))
        XCTAssertEqual(loaded, cache)
        XCTAssertTrue(cache.isFresh(now: now.addingTimeInterval(3_599)))
        XCTAssertFalse(cache.isFresh(now: now.addingTimeInterval(3_601)))
        XCTAssertFalse(cache.isFresh(now: now.addingTimeInterval(-10)), "時鐘倒退也算不新鮮")
        XCTAssertNotNil(cache.verifiedConfig)

        let impostor = AppConfigCache(config: config(), verdict: "impostor", fetchedAt: now)
        XCTAssertNil(impostor.verifiedConfig, "驗證不通過的設定值拿不出來")
        let unverifiable = AppConfigCache(config: nil, verdict: "unverifiable", fetchedAt: now)
        XCTAssertNil(unverifiable.verifiedConfig)
    }

    /// 雙向開啟 G5：AppConfig 讀回來之後要不要補一輪同步（純函式）。和上一輪閘門用的快取內容不同、而且可能改變
    /// 這個家庭的開關判斷才補；**開關從沒開過的家庭而 AppConfig 也不是開**，判斷一定不變，不補（逐行等於 1.16）。
    ///
    /// 負向對照：`needsFollowUpSync` 拿掉「開關從沒開過、AppConfig 也不是開就不補」→ 第三個斷言翻紅；
    /// 拿掉「和上一輪一樣就不補」→ 第二個斷言翻紅。
    func testFollowUpSyncOnlyWhenTheSwitchInputsChangeInAWayThatCanMatter() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func inputs(enabled: Bool, generation: Int64 = 1, minBuild: Int64 = 0, fetchedAt: Date = now) -> AppConfigGateInputs {
            AppConfigGateInputs(cache: AppConfigCache(config: config(enabled: enabled, minBuild: minBuild, generation: generation),
                                                      verdict: "trusted", fetchedAt: fetchedAt,
                                                      lastKnownMinBuild: minBuild, lastKnownGeneration: generation),
                                now: now)
        }
        let off = inputs(enabled: false)
        XCTAssertFalse(AppConfigGateInputs.needsFollowUpSync(usedByLastGate: nil, now: inputs(enabled: true),
                                                             familyEverOpened: true),
                       "這次開 App 還沒跑過閘門：接下來那一輪自然用新的快取")
        XCTAssertFalse(AppConfigGateInputs.needsFollowUpSync(usedByLastGate: off, now: off, familyEverOpened: true),
                       "和上一輪用的一樣：不補")
        XCTAssertFalse(AppConfigGateInputs.needsFollowUpSync(usedByLastGate: off, now: inputs(enabled: false, generation: 4, minBuild: 2),
                                                             familyEverOpened: false),
                       "鐵則：開關從沒開過的家庭、AppConfig 仍是關：判斷不會變，不多跑一輪")
        XCTAssertTrue(AppConfigGateInputs.needsFollowUpSync(usedByLastGate: off, now: inputs(enabled: true),
                                                            familyEverOpened: false),
                      "Austin 打開開關：從沒開過的家庭也要補一輪（建立者寫開）")
        XCTAssertTrue(AppConfigGateInputs.needsFollowUpSync(usedByLastGate: inputs(enabled: true), now: off,
                                                            familyEverOpened: true),
                      "kill switch：開過的家庭補一輪（建立者馬上寫關）")
        XCTAssertTrue(AppConfigGateInputs.needsFollowUpSync(usedByLastGate: inputs(enabled: true, generation: 1),
                                                            now: inputs(enabled: true, generation: 2), familyEverOpened: true),
                      "換世代")
        let stale = inputs(enabled: true, fetchedAt: now.addingTimeInterval(-7_200))
        XCTAssertFalse(stale.fresh)
        XCTAssertTrue(AppConfigGateInputs.needsFollowUpSync(usedByLastGate: stale, now: inputs(enabled: true),
                                                            familyEverOpened: true),
                      "上一輪用的是過期的快取（建立者寫不了開關）：讀到新鮮的就補")
        let unverifiable = AppConfigGateInputs(cache: AppConfigCache(config: nil, verdict: "unverifiable", fetchedAt: now),
                                               now: now)
        XCTAssertFalse(unverifiable.verified)
        XCTAssertNil(unverifiable.memberSyncEnabled, "沒有可信的設定值：開關那一半是空的")
        XCTAssertFalse(AppConfigGateInputs.needsFollowUpSync(usedByLastGate: off, now: unverifiable, familyEverOpened: false),
                       "從沒開過的家庭讀到不可信的記錄：不補")
    }

    // MARK: - 4b. §5.4 的延遲時數（6b 設計 §6.1、P5）

    /// 缺欄位 ＝ 24（不是 0）；驗證通過的值優先（過期也可用）；沒有就退回最後一次驗證通過的值；
    /// 明確 0 ＝ 立即；負值當 0；冒名的設定值拿不出來。
    func testHeldChildDeletionHoursFallBackToTwentyFourNotZero() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(AppConfigSwitch.heldChildDeletionHours(cache: nil), 24, "從沒讀過 AppConfig")
        var missing = config()
        missing.heldChildDeletionHours = nil
        XCTAssertEqual(AppConfigSwitch.heldChildDeletionHours(
            cache: AppConfigCache(config: missing, verdict: "trusted", fetchedAt: now)), 24, "記錄上沒有這個欄位")
        XCTAssertEqual(AppConfigSwitch.heldChildDeletionHours(
            cache: AppConfigCache(config: missing, verdict: "trusted", fetchedAt: now, lastKnownHeldHours: 6)), 6,
                       "缺欄位但以前讀過 → 最後一次的值")
        var zero = config()
        zero.heldChildDeletionHours = 0
        XCTAssertEqual(AppConfigSwitch.heldChildDeletionHours(
            cache: AppConfigCache(config: zero, verdict: "trusted", fetchedAt: now, lastKnownHeldHours: 6)), 0,
                       "明確 0 ＝ 立即，勝過最後一次的值")
        var negative = config()
        negative.heldChildDeletionHours = -5
        XCTAssertEqual(AppConfigSwitch.heldChildDeletionHours(
            cache: AppConfigCache(config: negative, verdict: "trusted", fetchedAt: now)), 0, "負值當 0")
        XCTAssertEqual(AppConfigSwitch.heldChildDeletionHours(
            cache: AppConfigCache(config: config(), verdict: "trusted", fetchedAt: now.addingTimeInterval(-86_400))), 24,
                       "過期也可用（它不是開關）")
        XCTAssertEqual(AppConfigSwitch.heldChildDeletionHours(
            cache: AppConfigCache(config: zero, verdict: "impostor", fetchedAt: now, lastKnownHeldHours: 12)), 12,
                       "冒名的設定值拿不出來 → 最後一次驗證通過的值")
        // 快取經 UserDefaults 一來一回，缺欄位仍是 nil、lastKnownHeldHours 留著。
        let suite = "AppConfigSwitchTests.heldHours"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        AppConfigCache(config: missing, verdict: "trusted", fetchedAt: now, lastKnownHeldHours: 6).save(to: defaults)
        let loaded = try XCTUnwrap(AppConfigCache.load(from: defaults))
        XCTAssertNil(loaded.config?.heldChildDeletionHours)
        XCTAssertEqual(loaded.lastKnownHeldHours, 6)
        // 6a 開發版存下來的快取（沒有版本欄位；當時 DTO 的時數非 optional，缺欄位被編成 0）：
        // 照樣解得開，而且 `load` 一次性把那個 0 修回 nil（有效值退回 24）——不修的話升級後第一小時
        // 延遲功能等於被關閉（P5，6b 驗收 B4）。
        let legacy = Data("""
        {"config":{"memberSyncEnabled":true,"generation":1,"minBuild":0,"heldChildDeletionHours":0},
         "verdict":"trusted","fetchedAt":0,"lastKnownMinBuild":0,"lastKnownGeneration":1}
        """.utf8)
        let raw = try JSONDecoder().decode(AppConfigCache.self, from: legacy)
        XCTAssertNil(raw.v, "6a 的檔沒有版本欄位")
        XCTAssertEqual(raw.config?.heldChildDeletionHours, 0, "raw 解碼原樣（修正在 load）")
        defaults.set(legacy, forKey: AppConfigCache.defaultsKey)
        let migrated = try XCTUnwrap(AppConfigCache.load(from: defaults))
        XCTAssertNil(migrated.config?.heldChildDeletionHours, "舊檔的 0 一定是缺欄位 → 修回 nil")
        XCTAssertNil(migrated.lastKnownHeldHours)
        XCTAssertEqual(migrated.v, AppConfigCache.currentVersion)
        XCTAssertEqual(AppConfigSwitch.heldChildDeletionHours(cache: migrated), 24,
                       "升級後第一小時仍是預設 24，不是立即發布")
        // 新版存檔（帶版本欄位）的明確 0 是真 0，load 不動它。
        AppConfigCache(config: zero, verdict: "trusted", fetchedAt: now).save(to: defaults)
        let explicitZero = try XCTUnwrap(AppConfigCache.load(from: defaults))
        XCTAssertEqual(explicitZero.v, AppConfigCache.currentVersion)
        XCTAssertEqual(explicitZero.config?.heldChildDeletionHours, 0, "新版的明確 0 不被修正")
        XCTAssertEqual(AppConfigSwitch.heldChildDeletionHours(cache: explicitZero), 0)
    }

    /// 正式 gateway 的 CKRecord → DTO：欄位不存在 → nil（不是 0）；存在 → 原值。
    func testAppConfigDTOKeepsAMissingHeldHoursFieldAsNil() {
        let record = CKRecord(recordType: "AppConfig", recordID: CKRecord.ID(recordName: AppConfigSwitch.recordName))
        record["memberSyncEnabled"] = 1 as NSNumber
        record["generation"] = 2 as NSNumber
        let missing = CloudKitFamilyCloudGateway.appConfigDTO(from: record)
        XCTAssertNil(missing.heldChildDeletionHours, "缺欄位 ＝ nil，有效值由 AppConfigSwitch 退回 24")
        XCTAssertTrue(missing.memberSyncEnabled)
        record["heldChildDeletionHours"] = 0 as NSNumber
        XCTAssertEqual(CloudKitFamilyCloudGateway.appConfigDTO(from: record).heldChildDeletionHours, 0, "明確 0 留 0")
        record["heldChildDeletionHours"] = 48 as NSNumber
        XCTAssertEqual(CloudKitFamilyCloudGateway.appConfigDTO(from: record).heldChildDeletionHours, 48)
    }

    /// 讀到缺欄位的 AppConfig 不會把以前記住的時數洗掉；讀到有欄位的就更新。
    @MainActor
    func testReaderKeepsTheLastKnownHeldHoursWhenTheFieldIsMissing() async throws {
        ICloudSignInTestOverride.forced = true
        defer { ICloudSignInTestOverride.forced = nil }
        let suite = "AppConfigSwitchTests.reader-held"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        AppConfigCache(config: config(), verdict: "trusted", fetchedAt: Date(timeIntervalSince1970: 1_700_000_000),
                       lastKnownMinBuild: 0, lastKnownGeneration: 1, lastKnownHeldHours: 12).save(to: defaults)
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(austin)
        var missing = config()
        missing.heldChildDeletionHours = nil
        await gateway.setAppConfig(missing)
        let reader = AppConfigReader(gateway: gateway, defaults: defaults)
        await reader.refreshIfStale(now: Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertNil(reader.cached?.verifiedConfig?.heldChildDeletionHours)
        XCTAssertEqual(reader.cached?.lastKnownHeldHours, 12, "缺欄位不洗掉最後一次的值")
        XCTAssertEqual(AppConfigSwitch.heldChildDeletionHours(cache: reader.cached), 12)
        var explicit = config()
        explicit.heldChildDeletionHours = 0
        await gateway.setAppConfig(explicit)
        await reader.refresh(now: Date(timeIntervalSince1970: 1_800_010_000))
        XCTAssertEqual(reader.cached?.lastKnownHeldHours, 0)
        XCTAssertEqual(AppConfigSwitch.heldChildDeletionHours(cache: reader.cached), 0)
    }

    // MARK: - 5. 讀取（AppConfigReader ＋ Fake gateway）

    @MainActor
    private func makeReader(_ gateway: FakeFamilyCloudGateway, suite: String) -> (AppConfigReader, UserDefaults) {
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return (AppConfigReader(gateway: gateway, defaults: defaults), defaults)
    }

    @MainActor
    func testReaderCachesATrustedConfig() async throws {
        ICloudSignInTestOverride.forced = true
        defer { ICloudSignInTestOverride.forced = nil }
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(austin)
        await gateway.setAppConfig(AppConfigDTO(
            memberSyncEnabled: true, generation: 3, minBuild: 9, heldChildDeletionHours: 24,
            note: nil, updatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            creatorUserRecordName: defaultOwner, lastModifiedUserRecordName: defaultOwner
        ))
        let (reader, defaults) = makeReader(gateway, suite: "AppConfigSwitchTests.reader1")
        defer { defaults.removePersistentDomain(forName: "AppConfigSwitchTests.reader1") }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        await reader.refreshIfStale(now: now)

        let cached = try XCTUnwrap(reader.cached)
        XCTAssertEqual(cached.verdict, "trusted")
        XCTAssertEqual(cached.verifiedConfig?.generation, 3)
        XCTAssertEqual(cached.lastKnownMinBuild, 9)
        XCTAssertEqual(cached.lastKnownGeneration, 3)
        XCTAssertEqual(cached.lastKnownHeldHours, 24, "6b：延遲時數也記住最後一次驗證通過的值")
        XCTAssertEqual(AppConfigCache.load(from: defaults), cached, "要真的落地，冷啟動才讀得回來")

        // 新鮮的快取不再打 CloudKit。
        let before = await gateway.callCount("fetchAppConfig")
        await reader.refreshIfStale(now: now.addingTimeInterval(60))
        let after = await gateway.callCount("fetchAppConfig")
        XCTAssertEqual(before, after)
        // 過期就重讀。
        await reader.refreshIfStale(now: now.addingTimeInterval(3_700))
        let refetched = await gateway.callCount("fetchAppConfig")
        XCTAssertEqual(refetched, after + 1)
    }

    @MainActor
    func testReaderMarksAnImpostorRecordAndKeepsNoConfig() async throws {
        ICloudSignInTestOverride.forced = true
        defer { ICloudSignInTestOverride.forced = nil }
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(stranger)
        await gateway.setAppConfig(AppConfigDTO(
            memberSyncEnabled: false, generation: 9, minBuild: 999, heldChildDeletionHours: 0,
            note: "我是冒名的", updatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            creatorUserRecordName: stranger, lastModifiedUserRecordName: stranger
        ))
        let (reader, defaults) = makeReader(gateway, suite: "AppConfigSwitchTests.reader2")
        defer { defaults.removePersistentDomain(forName: "AppConfigSwitchTests.reader2") }

        await reader.refreshIfStale()

        let cached = try XCTUnwrap(reader.cached)
        XCTAssertEqual(cached.verdict, "impostor")
        XCTAssertNil(cached.config, "冒名的內容一個欄位都不留")
        XCTAssertNil(cached.verifiedConfig)
        XCTAssertNil(cached.lastKnownMinBuild, "冒名的 minBuild 不可以被記住")
        // 而且它關不掉一個開著的家庭。
        XCTAssertTrue(AppConfigSwitch.effectiveOn(
            extSyncState: on(), verifiedConfig: cached.verifiedConfig, isFresh: cached.isFresh(),
            lastKnownMinBuild: cached.lastKnownMinBuild, thisBuild: 10, debugOverride: nil
        ))
    }

    /// 記錄根本不存在（還沒建）與 Production schema 還沒部署，都是「沒有可信的開關」，
    /// 不是「關閉的證據」。
    @MainActor
    func testMissingRecordAndUndeployedSchemaBothBecomeUnverifiable() async throws {
        ICloudSignInTestOverride.forced = true
        defer { ICloudSignInTestOverride.forced = nil }
        for code in [CKError.Code.unknownItem, .serverRejectedRequest] {
            let gateway = FakeFamilyCloudGateway()
            await gateway.setMe(austin)
            if code == .serverRejectedRequest {
                await gateway.setAppConfig(config())
                await gateway.setErrorAlways("fetchAppConfig", FamilyCloudError(code: .partialFailure, effectiveCode: code, message: "schema"))
            }
            let suite = "AppConfigSwitchTests.reader3.\(code.rawValue)"
            let (reader, defaults) = makeReader(gateway, suite: suite)
            defer { defaults.removePersistentDomain(forName: suite) }

            await reader.refreshIfStale()

            let cached = try XCTUnwrap(reader.cached, "\(code)")
            XCTAssertEqual(cached.verdict, "unverifiable", "\(code)")
            XCTAssertNil(cached.verifiedConfig, "\(code)")
        }
    }

    /// 離線：**不動快取**，沿用上一次的值（可能已經過期）。
    @MainActor
    func testOfflineKeepsTheOldCacheUntouched() async throws {
        ICloudSignInTestOverride.forced = true
        defer { ICloudSignInTestOverride.forced = nil }
        let suite = "AppConfigSwitchTests.reader4"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let old = AppConfigCache(config: config(minBuild: 5), verdict: "trusted",
                                 fetchedAt: Date(timeIntervalSince1970: 1_799_992_800),
                                 lastKnownMinBuild: 5, lastKnownGeneration: 1)
        old.save(to: defaults)

        let gateway = FakeFamilyCloudGateway()
        await gateway.goOffline()
        let reader = AppConfigReader(gateway: gateway, defaults: defaults)
        await reader.refreshIfStale()

        XCTAssertEqual(reader.cached, old, "離線不可以把快取洗掉")
        XCTAssertEqual(AppConfigCache.load(from: defaults), old)
    }

    /// fail-closed：`__defaultOwner__` ＋ 這台拿不到 userRecordName（離線／沒登入）。
    @MainActor
    func testUnavailableIdentityMakesTheConfigUnverifiable() async throws {
        ICloudSignInTestOverride.forced = true
        defer { ICloudSignInTestOverride.forced = nil }
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(nil)
        await gateway.setAppConfig(AppConfigDTO(
            memberSyncEnabled: true, generation: 1, minBuild: 0, heldChildDeletionHours: 24,
            note: nil, updatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            creatorUserRecordName: defaultOwner, lastModifiedUserRecordName: defaultOwner
        ))
        let suite = "AppConfigSwitchTests.reader5"
        let (reader, defaults) = makeReader(gateway, suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        await reader.refreshIfStale()

        XCTAssertEqual(reader.cached?.verdict, "unverifiable")
        XCTAssertNil(reader.cached?.verifiedConfig)
    }

    /// 沒登入 iCloud 的裝置一律不碰 CloudKit（和所有同步入口同一道守門）。
    @MainActor
    func testSignedOutDeviceNeverTouchesCloudKit() async {
        ICloudSignInTestOverride.forced = false
        defer { ICloudSignInTestOverride.forced = nil }
        let gateway = FakeFamilyCloudGateway()
        await gateway.setAppConfig(config())
        let suite = "AppConfigSwitchTests.reader6"
        let (reader, defaults) = makeReader(gateway, suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        await reader.refreshIfStale()

        let calls = await gateway.calls
        XCTAssertTrue(calls.isEmpty, "未登入就不該有任何雲端呼叫，實際是 \(calls)")
        XCTAssertNil(reader.cached)
    }

    // MARK: - 4. §7.3 隱藏選單「同步實驗室」（PR7 §4）

    /// 隱藏選單在 production（App Store）環境不出現：入口用的就是
    /// `DebugSwitchOverride.isAvailable`（`syncLabAvailable()` 內），production 在
    /// 環境那一層就斷——連 Austin 的帳號也一樣（同 `testProductionNeverAllowsTheOverrideEvenForAustin`
    /// 與真值表）。這裡另外釘 UI 層的三態對應：Picker 選項 ↔ `setStored` 的值。
    @MainActor
    func testSyncLabOverrideChoiceRoundTripsAndProductionStaysHidden() {
        // production／TestFlight 同一顆執行檔：只有執行期 environment 分得開，入口必斷。
        for name in [austin, stranger, "_nobody", nil] {
            XCTAssertFalse(DebugSwitchOverride.isAvailable(environment: .production, userRecordName: name),
                           "production 永遠看不到隱藏選單（name=\(name ?? "nil")）")
            XCTAssertFalse(DebugSwitchOverride.isAvailable(environment: nil, userRecordName: name),
                           "拿不到環境＝fail-closed")
        }

        // Picker 三態 ↔ stored 值（follow=nil、forceOn=true、forceOff=false）。
        for choice in SyncLabView.OverrideChoice.allCases {
            XCTAssertEqual(SyncLabView.OverrideChoice.from(stored: choice.storedValue), choice)
        }
        XCTAssertNil(SyncLabView.OverrideChoice.follow.storedValue, "清除覆寫＝選回跟隨遠端＝移除 key")
        XCTAssertEqual(SyncLabView.OverrideChoice.forceOn.storedValue, true)
        XCTAssertEqual(SyncLabView.OverrideChoice.forceOff.storedValue, false)

        // verdict 三態的顯示對應（診斷區）。
        XCTAssertEqual(SyncLabView.verdictText("trusted"), String(localized: "可信"))
        XCTAssertEqual(SyncLabView.verdictText("impostor"), String(localized: "不可信"))
        XCTAssertEqual(SyncLabView.verdictText("unverifiable"), String(localized: "無法驗證"))
    }

    // MARK: - 5. 實測前必修 A：覆寫決定建立者寫出的開關與 generation（純函式）

    private func off(_ generation: Int64 = 1) -> ExtSyncState {
        ExtSyncState(on: false, generation: generation, decidedAt: .now)
    }

    /// 覆寫＝開：AppConfig 是新鮮可信的 0 也照樣寫 `on = true`（Austin 的家庭第一次打開就靠這一條）；
    /// generation 依序取驗證過的 AppConfig → 最後一次驗證過的值 → 記錄上的值 → 0。不看新鮮度與 minBuild。
    func testOverrideOnWritesTheSwitchOnWithTheBestKnownGeneration() {
        let first = AppConfigSwitch.creatorStateWrite(
            verifiedConfig: config(enabled: false, generation: 0), isFresh: true,
            current: nil, thisBuild: 10, debugOverride: true)
        XCTAssertEqual(first?.on, true, "記錄上還沒有開關：覆寫＝開要寫出 on")
        XCTAssertEqual(first?.generation, 0)

        let stale = AppConfigSwitch.creatorStateWrite(
            verifiedConfig: config(enabled: false, minBuild: 999, generation: 2), isFresh: false,
            current: off(1), thisBuild: 10, debugOverride: true)
        XCTAssertEqual(stale?.on, true, "覆寫蓋過新鮮度與 minBuild")
        XCTAssertEqual(stale?.generation, 2, "驗證過的 AppConfig generation（過期也算）")

        let lastKnown = AppConfigSwitch.creatorStateWrite(
            verifiedConfig: nil, isFresh: false, current: off(1), thisBuild: 10,
            debugOverride: true, lastKnownGeneration: 3)
        XCTAssertEqual(lastKnown?.generation, 3, "沒有可信的 AppConfig → 最後一次驗證過的值")

        let fromRecord = AppConfigSwitch.creatorStateWrite(
            verifiedConfig: nil, isFresh: false, current: off(4), thisBuild: 10, debugOverride: true)
        XCTAssertEqual(fromRecord?.generation, 4, "再沒有 → 沿用記錄上的值")
        XCTAssertEqual(fromRecord?.on, true)

        XCTAssertNil(AppConfigSwitch.creatorStateWrite(
            verifiedConfig: config(enabled: false, generation: 1), isFresh: true,
            current: on(1), thisBuild: 10, debugOverride: true), "記錄上已經是一樣的值：不必寫")
    }

    /// 覆寫＝關：記錄上有開關才寫 `on = false`；**記錄上本來沒有 extSyncState 就不寫**（必修 A (b)）。
    func testOverrideOffWritesOffOnlyWhenTheRecordAlreadyHasASwitch() {
        XCTAssertNil(AppConfigSwitch.creatorStateWrite(
            verifiedConfig: config(enabled: true, generation: 1), isFresh: true,
            current: nil, thisBuild: 10, debugOverride: false),
                     "開關從沒開過的家庭，覆寫＝關也一個位元都不多（AppConfig 說開也一樣）")
        XCTAssertNil(AppConfigSwitch.creatorStateWrite(
            verifiedConfig: nil, isFresh: false, current: nil, thisBuild: 10, debugOverride: false))

        let closing = AppConfigSwitch.creatorStateWrite(
            verifiedConfig: config(enabled: true, generation: 1), isFresh: true,
            current: on(1), thisBuild: 10, debugOverride: false)
        XCTAssertEqual(closing?.on, false, "記錄上是開：覆寫＝關要把 off 寫出去（成員才會照 extSyncState 停）")
        XCTAssertEqual(closing?.generation, 1, "關閉不換世代")

        XCTAssertNil(AppConfigSwitch.creatorStateWrite(
            verifiedConfig: config(enabled: true, generation: 1), isFresh: true,
            current: off(1), thisBuild: 10, debugOverride: false), "已經是 off：不必寫")
    }

    /// 必修 A (c)：寫出去的 generation 一律不小於記錄上的——有覆寫、沒有覆寫都一樣。
    /// 修正前（AppConfigSwitch.swift:197）「只要不同就寫」，AppConfig 比記錄小時會把 generation 往回寫。
    func testTheWrittenGenerationNeverGoesBelowTheRecord() {
        let killSwitch = AppConfigSwitch.creatorStateWrite(
            verifiedConfig: config(enabled: false, generation: 1), isFresh: true,
            current: on(2), thisBuild: 10)
        XCTAssertEqual(killSwitch?.on, false)
        XCTAssertEqual(killSwitch?.generation, 2, "AppConfig 是 1、記錄上是 2：關閉時沿用 2，不倒退")

        XCTAssertNil(AppConfigSwitch.creatorStateWrite(
            verifiedConfig: config(enabled: true, generation: 1), isFresh: true,
            current: on(2), thisBuild: 10), "開關相同、AppConfig 的 generation 比較小：什麼都不寫")

        XCTAssertNil(AppConfigSwitch.creatorStateWrite(
            verifiedConfig: config(enabled: false, generation: 1), isFresh: true,
            current: on(3), thisBuild: 10, debugOverride: true), "覆寫＝開也不把 3 寫回 1")

        let overrideOff = AppConfigSwitch.creatorStateWrite(
            verifiedConfig: config(enabled: true, generation: 1), isFresh: true,
            current: on(3), thisBuild: 10, debugOverride: false)
        XCTAssertEqual(overrideOff?.generation, 3, "覆寫＝關也沿用記錄上較大的 generation")

        let bump = AppConfigSwitch.creatorStateWrite(
            verifiedConfig: config(enabled: true, generation: 3), isFresh: true,
            current: on(2), thisBuild: 10)
        XCTAssertEqual(bump?.generation, 3, "真的變大才換世代")
    }

    /// 沒有覆寫時照舊（6a 的四條）：開關從沒開過的家庭、AppConfig 是「關」→ 不寫。
    func testWithoutOverrideANeverOpenedFamilyStillWritesNothing() {
        XCTAssertNil(AppConfigSwitch.creatorStateWrite(
            verifiedConfig: config(enabled: false, generation: 0), isFresh: true,
            current: nil, thisBuild: 10))
        XCTAssertNil(AppConfigSwitch.creatorStateWrite(
            verifiedConfig: config(enabled: true, generation: 1), isFresh: false,
            current: nil, thisBuild: 10), "過期的 AppConfig 不算數")
        XCTAssertNil(AppConfigSwitch.creatorStateWrite(
            verifiedConfig: config(enabled: true, minBuild: 11, generation: 1), isFresh: true,
            current: nil, thisBuild: 10), "被 minBuild 擋掉的 build 不替全家開")
        XCTAssertEqual(AppConfigSwitch.creatorStateWrite(
            verifiedConfig: config(enabled: true, generation: 1), isFresh: true,
            current: nil, thisBuild: 10)?.on, true)
    }

    // MARK: - 6. 實測前必修第二輪（建議一）：由關轉開一定要換過世代

    /// 關閉那一輪建立者照 1.16 上傳的星星已經含 outbox 裡還沒發布的事件；沒換世代就重開，那些事件仍是目前世代、
    /// 會被再套一次。所以「由關轉開」要求關閉之後 extEpoch 換過（`offEpoch` ≠ 現在的 epoch），或這一次就把
    /// generation 加大。覆寫與 AppConfig 兩條路同一條規則。
    ///
    /// 負向對照：`reopenNeedsNewGeneration` 一律回 false → 前兩個斷言必紅（沒換世代也照樣重開）。
    func testReopeningWithoutANewGenerationIsBlockedOnBothPaths() {
        let closedAtE1 = ExtSyncState(on: false, generation: 1, decidedAt: .now, offEpoch: "E1")

        let viaOverride = AppConfigSwitch.creatorStateDecision(
            verifiedConfig: config(enabled: false, generation: 1), isFresh: true,
            current: closedAtE1, thisBuild: 10, debugOverride: true, currentEpoch: "E1")
        XCTAssertNil(viaOverride.write, "覆寫由關轉開、關閉之後沒換過世代：不寫（開關維持關閉）")
        XCTAssertTrue(viaOverride.reopenBlocked)

        let viaAppConfig = AppConfigSwitch.creatorStateDecision(
            verifiedConfig: config(enabled: true, generation: 1), isFresh: true,
            current: closedAtE1, thisBuild: 10, currentEpoch: "E1")
        XCTAssertNil(viaAppConfig.write, "AppConfig 改回 1 卻沒把 generation 加 1：同一條規則")
        XCTAssertTrue(viaAppConfig.reopenBlocked)
        XCTAssertTrue(AppConfigSwitch.overrideReopenBlocked(debugOverride: true, current: closedAtE1,
                                                            currentEpoch: "E1",
                                                            verifiedConfig: config(enabled: false, generation: 1),
                                                            lastKnownGeneration: 1, isCreatorDevice: true),
                      "覆寫＝開被擋下時，這台（建立者）的 effectiveOn 也要當成關閉")
        // 實測前必修第三輪（必修一）：成員裝置的強制開啟不擋——成員的事件只經過帳本進家庭資料，不會被重複套用。
        XCTAssertFalse(AppConfigSwitch.overrideReopenBlocked(debugOverride: true, current: closedAtE1,
                                                             currentEpoch: "E1",
                                                             verifiedConfig: config(enabled: false, generation: 1),
                                                             lastKnownGeneration: 1, isCreatorDevice: false),
                       "成員選強制開啟：不論記錄是不是關、有沒有換世代，都照成員路線走")
        XCTAssertFalse(AppConfigSwitch.overrideReopenBlocked(debugOverride: true,
                                                             current: ExtSyncState(on: false, generation: 1, decidedAt: .now),
                                                             currentEpoch: "E1", verifiedConfig: nil,
                                                             lastKnownGeneration: nil, isCreatorDevice: false),
                       "舊資料（沒有 offEpoch）也一樣：成員不擋")

        // 這一次就把 generation 加大 → 同一次寫入換世代，可以開。
        let bumped = AppConfigSwitch.creatorStateDecision(
            verifiedConfig: config(enabled: true, generation: 2), isFresh: true,
            current: closedAtE1, thisBuild: 10, currentEpoch: "E1")
        XCTAssertEqual(bumped.write?.on, true)
        XCTAssertEqual(bumped.write?.generation, 2)
        XCTAssertNil(bumped.write?.offEpoch, "開著的狀態不帶 offEpoch")

        // 實測腳本 10-5／10-6：關閉期間先把 generation 加 1（記錄上 epoch 已經換成 E2）→ 10-6 重開不必再加。
        let closedThenRotated = ExtSyncState(on: false, generation: 2, decidedAt: .now, offEpoch: "E1")
        let reopenAfterRotation = AppConfigSwitch.creatorStateDecision(
            verifiedConfig: config(enabled: false, generation: 2), isFresh: true,
            current: closedThenRotated, thisBuild: 10, debugOverride: true, currentEpoch: "E2")
        XCTAssertEqual(reopenAfterRotation.write?.on, true)
        XCTAssertEqual(reopenAfterRotation.write?.generation, 2, "世代在 10-5 已經換過，這一次不再換")
        XCTAssertFalse(reopenAfterRotation.reopenBlocked)
        XCTAssertFalse(AppConfigSwitch.overrideReopenBlocked(debugOverride: true, current: closedThenRotated,
                                                             currentEpoch: "E2", verifiedConfig: nil,
                                                             lastKnownGeneration: 2, isCreatorDevice: true))

        // 舊資料（關閉狀態沒有 offEpoch）：不知道關閉之後換過沒有 → 保守地擋下，除非這一次就加大 generation。
        let legacyClosed = ExtSyncState(on: false, generation: 1, decidedAt: .now)
        XCTAssertTrue(AppConfigSwitch.creatorStateDecision(
            verifiedConfig: nil, isFresh: false, current: legacyClosed, thisBuild: 10,
            debugOverride: true, currentEpoch: "E1").reopenBlocked)
        // 記錄上本來沒有開關（第一次打開）或沒有 epoch（這一次會建新的）：不擋。
        XCTAssertEqual(AppConfigSwitch.creatorStateDecision(
            verifiedConfig: config(enabled: true, generation: 1), isFresh: true,
            current: nil, thisBuild: 10, currentEpoch: nil).write?.on, true)
        XCTAssertFalse(AppConfigSwitch.reopenNeedsNewGeneration(current: legacyClosed, currentEpoch: nil,
                                                                desiredGeneration: 1))
    }

    /// 由開轉關時記下這一刻的 epoch（`offEpoch`）；關閉期間只改 generation 的寫入沿用它（那一次寫入會換世代，
    /// 但「關閉那一刻的世代」沒變）；寫進哪一筆記錄就以那一筆重算（衝突重試）。
    func testClosingRecordsTheEpochItClosedAt() {
        // 整秒：線上格式是 ISO8601，只到秒（下面最後一段要一來一回比對）。
        let t = Date(timeIntervalSince1970: 1_790_000_000)
        let open = ExtSyncState(on: true, generation: 1, decidedAt: t)
        let closing = AppConfigSwitch.creatorStateDecision(
            verifiedConfig: config(enabled: false, generation: 1), isFresh: true,
            current: open, thisBuild: 10, currentEpoch: "E1").write
        XCTAssertEqual(closing?.on, false)
        XCTAssertEqual(closing?.offEpoch, "E1")

        let closedAtE1 = ExtSyncState(on: false, generation: 1, decidedAt: t, offEpoch: "E1")
        let bumpWhileClosed = AppConfigSwitch.creatorStateDecision(
            verifiedConfig: config(enabled: false, generation: 2), isFresh: true,
            current: closedAtE1, thisBuild: 10, currentEpoch: "E1").write
        XCTAssertEqual(bumpWhileClosed?.generation, 2)
        XCTAssertEqual(bumpWhileClosed?.offEpoch, "E1", "關閉期間的寫入沿用關閉那一刻的 epoch")

        // 衝突重試：較新的記錄已經被另一台關掉（offEpoch＝E0）→ 以那一筆為準。
        let resolved = ExtSyncState(on: false, generation: 1, decidedAt: .now)
            .resolvingOffEpoch(against: ExtSyncState(on: false, generation: 1, decidedAt: .now, offEpoch: "E0"),
                               recordEpoch: "E9", writtenEpoch: "E9")
        XCTAssertEqual(resolved.offEpoch, "E0")
        XCTAssertNil(ExtSyncState(on: true, generation: 1, decidedAt: .now)
            .resolvingOffEpoch(against: closedAtE1, recordEpoch: "E1", writtenEpoch: "E1").offEpoch)

        // 線上格式：沒有 offEpoch 就不寫這個 key（舊版 1.17 解碼一樣過）。
        let data = try? JSONEncoder.snapshotEncoder.encode(open)
        let text = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        XCTAssertFalse(text.contains("offEpoch"))
        let withOff = (try? JSONEncoder.snapshotEncoder.encode(closedAtE1)).flatMap {
            try? JSONDecoder.snapshotDecoder.decode(ExtSyncState.self, from: $0)
        }
        XCTAssertEqual(withOff, closedAtE1, "一來一回不掉")
    }

    /// 規格 §9 F27 (e)：開關的關閉紀錄（`closedEpochs`／`epochsSinceClose`）在每一次寫開關時以這一筆記錄為準續帶。
    /// ```
    ///  開著換世代 E1→E2（沒關過）      → 兩個欄位都沒有（線上格式不多 key）
    ///  由開轉關（E2）                 → closed [E2]、since []
    ///  關閉期間加 generation（E2→E3）   → closed [E2]、since [E3]
    ///  重開、不換世代（10-5 之後的 10-6） → 照樣留著
    ///  開著加 generation（E3→E4）       → since [E3, E4]
    ///  再關一次（E4）、重開換世代（E5）  → closed [E2, E4]、since [E5]
    /// ```
    /// `closeHistory.isBeforeLastClose`：關閉之後才出現的 epoch 是 false，其餘（含更舊、掉出清單的）是 true；沒關過一律 false。
    ///
    /// 負向對照：由開轉關時不記（`closed.append` 拿掉）→ 這一支必紅，帳本那一條規則永遠不會作用。
    func testCloseHistoryIsRecordedAtEveryCloseAndCarriedAcrossReopens() throws {
        let t = Date(timeIntervalSince1970: 1_790_000_000)
        func write(_ on: Bool, _ generation: Int64, over recorded: ExtSyncState?, recordEpoch: String?,
                   writtenEpoch: String?) -> ExtSyncState {
            ExtSyncState(on: on, generation: generation, decidedAt: t)
                .resolvingOffEpoch(against: recorded, recordEpoch: recordEpoch, writtenEpoch: writtenEpoch)
        }
        let opened = ExtSyncState(on: true, generation: 1, decidedAt: t)
        let rotatedOpen = write(true, 2, over: opened, recordEpoch: "E1", writtenEpoch: "E2")
        XCTAssertNil(rotatedOpen.closedEpochs, "沒關過：不記")
        XCTAssertNil(rotatedOpen.epochsSinceClose)
        let neverClosedText = String(data: try JSONEncoder.snapshotEncoder.encode(rotatedOpen), encoding: .utf8) ?? ""
        XCTAssertFalse(neverClosedText.contains("closedEpochs"), "從沒關過的家庭線上格式不多任何 key")
        XCTAssertFalse(neverClosedText.contains("epochsSinceClose"))
        XCTAssertFalse(rotatedOpen.closeHistory.isBeforeLastClose("E1"), "沒關過：沒有任何 epoch 算關閉之前")

        let closed = write(false, 2, over: rotatedOpen, recordEpoch: "E2", writtenEpoch: "E2")
        XCTAssertEqual(closed.closedEpochs, ["E2"])
        XCTAssertEqual(closed.epochsSinceClose, [])
        XCTAssertEqual(closed.offEpoch, "E2")
        let bumpedWhileOff = write(false, 3, over: closed, recordEpoch: "E2", writtenEpoch: "E3")
        XCTAssertEqual(bumpedWhileOff.closedEpochs, ["E2"])
        XCTAssertEqual(bumpedWhileOff.epochsSinceClose, ["E3"], "關閉期間換的世代在關閉之後")
        let reopened = write(true, 3, over: bumpedWhileOff, recordEpoch: "E3", writtenEpoch: "E3")
        XCTAssertNil(reopened.offEpoch)
        XCTAssertEqual(reopened.closedEpochs, ["E2"], "重開之後照樣留著（offEpoch 清掉了）")
        XCTAssertEqual(reopened.epochsSinceClose, ["E3"])
        let bumpedWhileOn = write(true, 4, over: reopened, recordEpoch: "E3", writtenEpoch: "E4")
        XCTAssertEqual(bumpedWhileOn.epochsSinceClose, ["E3", "E4"])
        XCTAssertTrue(bumpedWhileOn.closeHistory.isBeforeLastClose("E2"), "關閉那一刻的 epoch")
        XCTAssertTrue(bumpedWhileOn.closeHistory.isBeforeLastClose("E1"), "關閉之前開著換掉的 epoch 也算（只看 closedEpochs 不夠）")
        XCTAssertFalse(bumpedWhileOn.closeHistory.isBeforeLastClose("E3"))
        XCTAssertFalse(bumpedWhileOn.closeHistory.isBeforeLastClose("E4"))

        let closedAgain = write(false, 4, over: bumpedWhileOn, recordEpoch: "E4", writtenEpoch: "E4")
        XCTAssertEqual(closedAgain.closedEpochs, ["E2", "E4"])
        XCTAssertEqual(closedAgain.epochsSinceClose, [])
        XCTAssertTrue(closedAgain.closeHistory.isBeforeLastClose("E3"), "再關一次：之前的都在最後一次關閉之前")
        let reopenedRotating = write(true, 5, over: closedAgain, recordEpoch: "E4", writtenEpoch: "E5")
        XCTAssertEqual(reopenedRotating.closedEpochs, ["E2", "E4"])
        XCTAssertEqual(reopenedRotating.epochsSinceClose, ["E5"])
        XCTAssertFalse(reopenedRotating.closeHistory.isBeforeLastClose("E5"))
        XCTAssertTrue(reopenedRotating.closeHistory.isBeforeLastClose("E4"))

        // 線上格式一來一回不掉。
        let roundTrip = try JSONDecoder.snapshotDecoder.decode(ExtSyncState.self,
                                                                from: JSONEncoder.snapshotEncoder.encode(reopenedRotating))
        XCTAssertEqual(roundTrip, reopenedRotating)

        // 這一版之前就關了（記錄上是關、有 offEpoch、沒有關閉紀錄），關閉期間換過一次世代（E9），這一次重開再換（E10）。
        let legacyClosed = ExtSyncState(on: false, generation: 7, decidedAt: t, offEpoch: "E0")
        let migrated = write(true, 8, over: legacyClosed, recordEpoch: "E9", writtenEpoch: "E10")
        XCTAssertEqual(migrated.closedEpochs, ["E0"])
        XCTAssertEqual(migrated.epochsSinceClose, ["E9", "E10"])
        XCTAssertTrue(migrated.closeHistory.isBeforeLastClose("E0"))
        XCTAssertFalse(migrated.closeHistory.isBeforeLastClose("E9"))

        // 上限：關閉紀錄留最近 5 筆；關閉之後的 epoch 留最近 64 筆（掉出去的被當成關閉之前：保守）。
        var state = opened
        var epochNumber = 1
        for _ in 0 ..< 7 {
            state = write(false, state.generation, over: state, recordEpoch: "C\(epochNumber)", writtenEpoch: "C\(epochNumber)")
            epochNumber += 1
            state = write(true, state.generation + 1, over: state, recordEpoch: "C\(epochNumber - 1)",
                          writtenEpoch: "C\(epochNumber)")
        }
        XCTAssertEqual(state.closedEpochs?.count, ExtSyncState.closedEpochLimit)
        XCTAssertEqual(state.closedEpochs?.last, "C7")
        for _ in 0 ..< ExtSyncState.epochsSinceCloseLimit + 2 {
            state = write(true, state.generation + 1, over: state, recordEpoch: "C\(epochNumber)",
                          writtenEpoch: "C\(epochNumber + 1)")
            epochNumber += 1
        }
        XCTAssertEqual(state.epochsSinceClose?.count, ExtSyncState.epochsSinceCloseLimit)
        XCTAssertTrue(state.closeHistory.isBeforeLastClose("C8"), "掉出清單的關閉之後 epoch：保守當成關閉之前")
        XCTAssertFalse(state.closeHistory.isBeforeLastClose("C\(epochNumber)"))
    }

    /// 同步閘門的覆寫讀法（必修 A (a)）：讀不到環境或身分是 `.notReady`，**不是** `.none`——
    /// `.none` 會讓試跑中的家庭照 AppConfig＝0 被寫成 off。沒存值的裝置不論環境與身分一律 `.none`。
    func testOverrideReadingIsNotReadyUntilEnvironmentAndIdentityAreKnown() {
        let defaults = UserDefaults(suiteName: "AppConfigSwitchTests.overrideReading")!
        defaults.removePersistentDomain(forName: "AppConfigSwitchTests.overrideReading")
        defer { defaults.removePersistentDomain(forName: "AppConfigSwitchTests.overrideReading") }

        var context = DebugOverrideContext()
        XCTAssertEqual(context.reading(in: defaults), .none, "沒存值：環境與身分都不必讀")
        context.environment = .sandbox
        context.userRecordName = austin
        XCTAssertEqual(context.reading(in: defaults), .none)

        DebugSwitchOverride.setStored(true, in: defaults)
        XCTAssertEqual(DebugOverrideContext().reading(in: defaults), .notReady, "冷啟動：環境還沒讀到")
        XCTAssertEqual(DebugOverrideContext(environment: .sandbox, userRecordName: nil).reading(in: defaults),
                       .notReady, "環境讀到了、身分還沒")
        XCTAssertEqual(DebugOverrideContext(environment: .production, userRecordName: nil).reading(in: defaults),
                       .none, "App Store 環境：存下的值不算數（連身分都不必問）")
        XCTAssertEqual(DebugOverrideContext(environment: .sandbox, userRecordName: "_nobody").reading(in: defaults),
                       .none, "不在允許名單")
        XCTAssertEqual(context.reading(in: defaults), .value(true))
        XCTAssertEqual(DebugOverrideContext(environment: .xcode, userRecordName: stranger).reading(in: defaults),
                       .value(true))
        DebugSwitchOverride.setStored(false, in: defaults)
        XCTAssertEqual(context.reading(in: defaults), .value(false))
        XCTAssertEqual(context.reading(in: defaults).overrideValue, false)
        XCTAssertNil(DebugOverrideReading.notReady.overrideValue)
        XCTAssertNil(DebugOverrideReading.none.overrideValue)
    }
}
