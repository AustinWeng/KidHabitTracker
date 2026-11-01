import CloudKit
import SwiftData
import XCTest
@testable import KidHabitTracker

/// 1.17.4 第 2 項：同一個 Apple ID 用代碼加入時不再建第二個 Family（`DESIGN_dup_children_guard.md` 第 2 節）。
///
/// 事故的形狀：建立者 C（Apple ID X）有家庭；同一個 Apple ID 的 iPad I 空 store、iCloud 同步開著，用代碼加入 →
/// 加入時新建一個 Family（＋家長、每個小孩一列），私有庫鏡射再把 C 的 Family 帶進來 → I 上兩個 Family、同 id 的小孩兩列。
///
///   I 查代碼 ──► 記錄的建立者＝自己、鏡射開著 ──► 不建 Family，記下等待 ──► 鏡射帶來 C 的家庭 ──► 接上代碼、角色 unknown
///
/// | 測試 | 劇本 |
/// |---|---|
/// | `testSameAppleIDJoinWaitsForMirror` | 上面那條：I 只有 1 個 Family、小孩一列、家長只有 C 的那位、角色 unknown；I 下一輪走建立者路線 |
/// | `testSameAppleIDJoinWithICloudOffStillJoins` | I 的 iCloud 同步關著：照舊加入（沒有鏡射就不會重複），加一句警告 |
/// | `testArrivedFamilyUnrelatedIsNotAttached` | 等待中鏡射帶來的是另一個家庭（小孩 id 不交集）：不寫代碼、等待留著 |
/// | `testJoinRechecksStoreBeforeCreatingFamily` | 查詢之後、按加入之前鏡射先到（拿不到身分＝照舊加入那一支）：不建 Family，改成接上 |
///
/// **加入流程的資料面**（`onboardingSearch`／`onboardingJoin`／`contentViewSawFamilies`）照 `OnboardingView` 與
/// `ContentView` 逐行照抄；**鏡射**（`mirrorCreatorFamily`）是最小替身：以同樣的 id 複製 Family 與每一位家人，再把
/// canonical 合併進去補上範本與指派。設計第 4 節的 G17（`mirror`）、G18（`joinByCode`）由實作者 A 在
/// `TimeTravelHarness+Mirror.swift` 寫；兩邊合併後這幾個輔助可以換成 A 的版本。
@MainActor
final class SameAppleIDJoinScenarioTests: TimeTravelSyncHarness {

    override var perDeviceKeys: [String] {
        super.perDeviceKeys + [PendingSameAppleIDJoin.key, ICloudImportGate.mirroringActiveKey,
                               FamilyRoleStore.needsPINSetupAfterJoinKey]
    }

    /// 查代碼的結果（`OnboardingView.searchFamily` 之後畫面上的狀態）。
    struct SearchResult {
        var snapshot: FamilySnapshotData
        /// 進了「等 iCloud 帶過來」的等待頁（沒有加入表單）。
        var waiting: Bool
        /// 加入表單多一句「之後不要在這台打開『啟用 iCloud 同步』」。
        var warned: Bool
    }

    // MARK: - 劇本

    func testSameAppleIDJoinWaitsForMirror() async throws {
        let p = try await bringUpWithParent()
        let kid = p.seed.kidId
        let ipad = try await makeEmptySibling()

        let search = try await onboardingSearch(code, on: ipad)
        if !search.waiting {
            try await onboardingJoin(search, code: code, parentName: "Ruby-iPad", on: ipad)
        }
        XCTAssertTrue(search.waiting, "同一個 Apple ID、鏡射開著 → 等 iCloud 帶過來，不加入")
        XCTAssertFalse(search.warned)

        let family = try mirrorCreatorFamily(from: p.creator, into: ipad)
        try await contentViewSawFamilies(on: ipad)

        let families = try ipad.context.fetch(FetchDescriptor<Family>())
        XCTAssertEqual(families.count, 1, "I 只有 1 個 Family（鏡射帶來的那一個）")
        XCTAssertEqual(rows(of: kid, in: ipad).count, 1, "小孩只有一列")
        let parents = try ipad.context.fetch(FetchDescriptor<UserProfile>()).filter { $0.role == .parent }.map(\.name)
        XCTAssertEqual(parents, ["Ruby"], "家長只有建立者那一位（沒有加入時新建的家長）")
        XCTAssertEqual(UserDefaults.standard.string(forKey: "familyCode"), code, "接上家庭代碼")
        XCTAssertNil(FamilyRoleStore.stored(), "角色 unknown（同設定頁「重新連結」）")
        XCTAssertNil(UserDefaults.standard.object(forKey: PendingSameAppleIDJoin.key), "等待清掉")

        guard families.count == 1 else { return }
        let live = try await adopt(ipad, family: family)
        try await round(live, "I 接上之後第一輪")
        XCTAssertEqual(live.service.twoWaySyncRoute, .creator, "I 走建立者路線")
        XCTAssertNil(live.service.syncError, live.service.syncError ?? "")
    }

    func testSameAppleIDJoinWithICloudOffStillJoins() async throws {
        let p = try await bringUpWithParent()
        let kid = p.seed.kidId
        let ipad = try await makeEmptySibling()
        UserDefaults.standard.set(false, forKey: TravelShareSettings.iCloudSyncKey)
        defer { UserDefaults.standard.set(true, forKey: TravelShareSettings.iCloudSyncKey) }

        let search = try await onboardingSearch(code, on: ipad)
        XCTAssertFalse(search.waiting, "iCloud 同步關著：沒有鏡射，照舊加入")
        XCTAssertTrue(search.warned, "加一句「之後不要在這台打開『啟用 iCloud 同步』」")
        try await onboardingJoin(search, code: code, parentName: "Ruby-iPad", on: ipad)
        XCTAssertEqual(try ipad.context.fetch(FetchDescriptor<Family>()).count, 1, "建了一個 Family")
        XCTAssertEqual(rows(of: kid, in: ipad).count, 1)
        XCTAssertEqual(UserDefaults.standard.string(forKey: "familyCode"), code)
        XCTAssertEqual(FamilyRoleStore.stored(), .member, "照舊：用代碼加入的是 member")
        XCTAssertNil(UserDefaults.standard.object(forKey: PendingSameAppleIDJoin.key), "沒有等待")
        _ = p
    }

    func testArrivedFamilyUnrelatedIsNotAttached() async throws {
        let p = try await bringUpWithParent()
        let ipad = try await makeEmptySibling()

        let search = try await onboardingSearch(code, on: ipad)
        if !search.waiting {
            try await onboardingJoin(search, code: code, parentName: "Ruby-iPad", on: ipad)
        }
        XCTAssertTrue(search.waiting, "前置：等 iCloud 帶過來")

        // 鏡射帶來的是這個 Apple ID 的另一個家庭（小孩 id 和查到的快照沒有交集）。
        let other = Family(name: "另一個家庭", parentPIN: "1234")
        ipad.context.insert(other)
        let stranger = UserProfile(family: other, name: "小倢", role: .child, avatarName: "figure.child")
        ipad.context.insert(stranger)
        try ipad.context.save()
        try await contentViewSawFamilies(on: ipad)

        XCTAssertEqual(try ipad.context.fetch(FetchDescriptor<Family>()).count, 1, "不建 Family")
        XCTAssertEqual(UserDefaults.standard.string(forKey: "familyCode") ?? "", "", "不相干的家庭不接代碼")
        XCTAssertNotNil(UserDefaults.standard.object(forKey: PendingSameAppleIDJoin.key), "等待留著")
        _ = p
    }

    func testJoinRechecksStoreBeforeCreatingFamily() async throws {
        let p = try await bringUpWithParent()
        let kid = p.seed.kidId
        let ipad = try await makeEmptySibling()
        // 拿不到這台的身分（記錄的建立者是實名）→ 關係 unknown → fail-open 照舊顯示加入表單。
        await gateway.setIdentityFailures(10)
        let search = try await onboardingSearch(code, on: ipad)
        await gateway.setIdentityFailures(0)
        XCTAssertFalse(search.waiting, "拿不到身分：照舊加入（fail-open）")

        // 查詢之後、按［加入家庭］之前，鏡射先到了。
        let family = try mirrorCreatorFamily(from: p.creator, into: ipad)
        try await onboardingJoin(search, code: code, parentName: "Ruby-iPad", on: ipad)
        try await contentViewSawFamilies(on: ipad)

        XCTAssertEqual(try ipad.context.fetch(FetchDescriptor<Family>()).count, 1, "按加入時 store 已經有 Family：不再建")
        XCTAssertEqual(rows(of: kid, in: ipad).count, 1, "小孩只有一列")
        XCTAssertEqual(UserDefaults.standard.string(forKey: "familyCode"), code, "改成接上代碼")
        XCTAssertNil(FamilyRoleStore.stored(), "角色 unknown")
        _ = family
    }

    // MARK: - 搭建

    /// `bringUp` ＋ 建立者那邊有一位家長「Ruby」、小孩有照片（鏡射帶得到、加入帶不到的東西）。
    private func bringUpWithParent() async throws -> TimeTravelPair {
        let p = try await bringUp(kidStars: 10)
        await switchTo(p.creator)
        let ruby = UserProfile(family: p.creator.family, name: "Ruby", role: .parent, avatarName: "person.fill")
        p.creator.context.insert(ruby)
        p.creator.kid(p.seed.kidId)?.avatarImageData = Data([0x89, 0x50, 0x4E, 0x47])
        try p.creator.context.save()
        try await round(p.creator, "建立者發布（有家長 Ruby）")
        return p
    }

    /// 同一個 Apple ID（`creatorId`）的 iPad，**store 是空的**（剛安裝）、iCloud 同步開著、主 store 以鏡射開起來。
    /// `TimeTravelDevice.family` 是一個沒有放進 store 的佔位（劇本只用這台的 context、服務與本機設定）；鏡射到了之後用
    /// `adopt` 換成真正的 Family。家庭代碼（共用 key）清掉＝這台還沒有代碼。
    private func makeEmptySibling() async throws -> TimeTravelDevice {
        let schema = Schema([
            Family.self, UserProfile.self, TaskTemplate.self,
            TaskAssignment.self, TaskInstance.self, Reward.self,
            RewardRedemption.self, StreakRecord.self, Achievement.self,
            LevelDefinition.self, GrowthRecord.self, PenaltyRecord.self,
            DiaryEntry.self,
            TravelTrip.self, TravelPlace.self, TravelPhoto.self,
        ])
        let container = try ModelContainer(
            for: schema, configurations: [ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)])
        let directory = root.appendingPathComponent("ipad-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let outbox = StarEventOutbox(directory: directory)
        let service = CloudKitSyncService(gateway: hooked, outbox: outbox,
                                          creatorStore: CreatorSyncStore(directory: directory))
        let placeholder = Family(name: "（佔位，不在 store）", parentPIN: "0000")
        let device = TimeTravelDevice(label: "ipad", me: creatorId, container: container,
                                      context: container.mainContext, family: placeholder,
                                      directory: directory, outbox: outbox, service: service, deviceId: "dev-I")
        clearDeviceIdentifierOverrideOnTeardown()
        device.defaults[ICloudImportGate.mirroringActiveKey] = true
        await switchTo(device)
        UserDefaults.standard.removeObject(forKey: "familyCode")
        XCTAssertEqual(try device.context.fetchCount(FetchDescriptor<Family>()), 0, "前置：I 的 store 是空的")
        return device
    }

    /// 鏡射到了之後，以真正的 Family 重新包一台（同一個 context、服務、目錄；本機設定原樣帶過去）。
    private func adopt(_ device: TimeTravelDevice, family: Family) async throws -> TimeTravelDevice {
        let live = TimeTravelDevice(label: "ipad-live", me: device.me, container: device.container,
                                    context: device.context, family: family, directory: device.directory,
                                    outbox: device.outbox, service: device.service, deviceId: device.deviceId)
        if current === device, let other = devices.first {
            await switchTo(other)
        }
        live.defaults = device.defaults
        setConfig(on: true, generation: 1, devices: [live])
        await switchTo(live)
        return live
    }

    /// 私有庫鏡射（最小替身）：以同樣的 id 複製建立者的 Family 與每一位家人（含照片、星星、時鐘），再把 canonical 合併
    /// 進去補上範本、指派與實例。
    @discardableResult
    private func mirrorCreatorFamily(from source: TimeTravelDevice, into target: TimeTravelDevice) throws -> Family {
        let src = source.family
        let family = Family(name: src.name, parentPIN: "0000")
        family.id = src.id
        family.parentPIN = src.parentPIN
        family.parentPINSalt = src.parentPINSalt
        family.createdAt = src.createdAt
        target.context.insert(family)
        for person in src.profiles ?? [] {
            let copy = UserProfile(family: family, name: person.name, role: person.role, avatarName: person.avatarName)
            copy.id = person.id
            copy.avatarImageData = person.avatarImageData
            copy.currentStars = person.currentStars
            copy.totalStarsEarned = person.totalStarsEarned
            copy.starsUpdatedAt = person.starsUpdatedAt
            copy.createdAt = person.createdAt
            copy.updatedAt = person.updatedAt
            target.context.insert(copy)
        }
        try target.context.save()
        let canonical = FamilySnapshotData(from: src, profiles: src.profiles ?? [], hiddenChildIds: [])
        try SnapshotMergeService.mergeRemote(canonical, into: family, context: target.context)
        return family
    }

    private func rows(of kid: UUID, in device: TimeTravelDevice) -> [UserProfile] {
        ((try? device.context.fetch(FetchDescriptor<UserProfile>())) ?? []).filter { $0.id == kid }
    }

    // MARK: - 產品碼 UI 動作的資料面（照 OnboardingView／ContentView 逐行照抄）

    /// `OnboardingView.searchFamily`：同一筆記錄順便判斷 Apple ID 關係 → `SameAppleIDJoinPolicy.decide` →
    /// `.waitForMirror` 記下等待（畫面換成等待頁），其他照舊顯示加入表單（`.joinWithWarning` 多一句警告）。
    private func onboardingSearch(_ code: String, on device: TimeTravelDevice) async throws -> SearchResult {
        await switchTo(device)
        let found = try await device.service.lookupFamilyForJoin(code: code)
        let decision = SameAppleIDJoinPolicy.decide(relation: found.relation)
        if decision == .waitForMirror {
            _ = SameAppleIDJoin.beginWaiting(code: code, snapshot: found.snapshot)
            return SearchResult(snapshot: found.snapshot, waiting: true, warned: false)
        }
        return SearchResult(snapshot: found.snapshot, waiting: false, warned: decision == .joinWithWarning)
    }

    /// `OnboardingView.joinFamily` 的資料面（PPV:1037-1108；旅行引擎的重設不在資料面）。
    private func onboardingJoin(_ search: SearchResult, code: String, parentName: String,
                                on device: TimeTravelDevice) async throws {
        await switchTo(device)
        let snapshot = search.snapshot
        let modelContext = device.context
        // 1.17.4：第一行再數一次 store 裡的 Family（有就不建，改走接上）。
        if SameAppleIDJoin.relinkIfStoreHasFamily(code: code, snapshot: snapshot, context: modelContext) != nil {
            return
        }
        let family = Family(name: snapshot.familyName, parentPIN: "0000")
        modelContext.insert(family)
        let parent = UserProfile(family: family, name: parentName.isEmpty ? "家長" : parentName,
                                 role: .parent, avatarName: "person.fill")
        modelContext.insert(parent)
        try SnapshotMergeService.mergeRemote(snapshot, into: family, context: modelContext)
        UserDefaults.standard.set(code, forKey: "familyCode")
        FamilyRoleStore.set(.member)
        UserDefaults.standard.set(true, forKey: "needsPINSetupAfterJoin")
    }

    /// `ContentView` 看到 `families`（或家人）變動：`resolvePendingSameAppleIDJoin` → `SameAppleIDJoin.resolveIfArrived`。
    private func contentViewSawFamilies(on device: TimeTravelDevice) async throws {
        await switchTo(device)
        let families = try device.context.fetch(FetchDescriptor<Family>())
        guard !families.isEmpty, PendingSameAppleIDJoin.load() != nil else { return }
        SameAppleIDJoin.resolveIfArrived(families: families)
    }
}
