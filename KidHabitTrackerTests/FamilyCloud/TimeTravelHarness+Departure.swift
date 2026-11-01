import XCTest
@testable import KidHabitTracker

// MARK: - 1.17.3 實作者 A 的骨架工具（設計 DESIGN_sync_followups_2.md 第 5 節 G11、G12）
//
// 兄弟成員裝置（同一個 Apple ID 的 B1、B2）各自的裝置識別碼，以及「離開／只清除這台」的資料面：
//
//   B1（p.member，dev-B1） ──寫──► family-<code>-m-<memberId> ◄──寫── B2（joinDistinctSibling，dev-B2）
//                                   activation.reviewedByDevice＝[tag(B1), tag(B2)]
//   B2 departThisDevice ──► prepare（送一輪）→ 盤點 → retire()（只摘 tag(B2)，或最後一台才告別＋刪除）
//
// 這裡的工具只新增、不改 `TimeTravelSyncHarness` 本體（`TimeTravelHarness.swift`）。骨架自測
// `testHarness_distinctSiblingTagsAreBothOnTheRecord` 放在 `TimeTravelDepartureScenarioTests`——寫在這個 extension 裡的
// `test…` 方法會被每一個 `TimeTravelSyncHarness` 子類別繼承、各跑一次（和既有的 `testHarness_…` 放法一致）。

/// `departThisDevice` 的結果。
struct TimeTravelDeparture {
    /// `prepare` 之後的盤點（送完一輪還剩幾筆沒傳回）。
    var readiness: MemberDeparture.Readiness
    /// `retire()` 的回傳值（true＝記錄已經不在伺服器上）。nil＝盤點要家長確認、劇本沒有確認，停在確認框前。
    var retired: Bool?
}

@MainActor
extension TimeTravelSyncHarness {

    // MARK: G11：離開／只清除這台

    /// 設定頁「離開家庭／只清除這台」成員分支（`SettingsView.armDeferredDeviceWipe`）的資料面：
    /// `makeDeparture` → `prepare`（先送一輪）→ 要確認而 `confirmUnsent` 為假就停 → `beforeRetire`（注入錯誤用）→ `retire()`。
    ///
    /// **不呼叫 `DeviceLocalWipe`**：它清的是行程共用的 key（`familyCode` 等），會讓其他裝置的劇本跟著壞；真機上那一步
    /// 在 `retire()` 之後、只影響本機 store，和公開庫上的記錄無關。之後劇本不再對這台跑 round。
    /// 錯誤要在 `prepare` 那一輪**之後**才注入（`beforeRetire`），不然會被 prepare 的同步吃掉。
    @discardableResult
    func departThisDevice(_ device: TimeTravelDevice, confirmUnsent: Bool = false,
                          beforeRetire: (@MainActor () async -> Void)? = nil,
                          _ label: String = "離開／只清除這台") async throws -> TimeTravelDeparture {
        await switchTo(device)
        let departure = device.service.makeDeparture(code: code)
        let readiness = await departure.prepare {
            _ = try? await self.round(device, "\(label)：先送一輪")
        }
        // round 可能切走了別台（不會，但保險）：retire 前再切回來。
        await switchTo(device)
        print("[TIME-TRAVEL] \(label) \(device.label)：盤點 \(readiness.unsentStarEvents) 筆沒傳回")
        if readiness.needsConfirmation && !confirmUnsent {
            return TimeTravelDeparture(readiness: readiness, retired: nil)
        }
        if let beforeRetire { await beforeRetire() }
        let retired = await departure.retire()
        print("[TIME-TRAVEL] \(label) \(device.label)：retire＝\(retired)")
        return TimeTravelDeparture(readiness: readiness, retired: retired)
    }

    /// App 冷啟動／回前景的清理佇列重試（`retryPendingMemberRecordCleanup`）在 `device` 上跑一次。
    ///
    /// `asLeftDevice`：真機離開之後本機的家庭代碼已經清掉；骨架裡 `familyCode` 是各台共用的 key，所以呼叫期間暫時拿掉、
    /// 呼叫完放回——不拿掉的話，D3 會把 detach 項目當成「這台又加入同一個家庭」而跳過。
    func drainCleanup(on device: TimeTravelDevice, asLeftDevice: Bool) async {
        await switchTo(device)
        let defaults = UserDefaults.standard
        let savedCode = defaults.string(forKey: "familyCode")
        if asLeftDevice { defaults.removeObject(forKey: "familyCode") }
        await device.service.retryPendingMemberRecordCleanup()
        if asLeftDevice {
            if let savedCode { defaults.set(savedCode, forKey: "familyCode") }
        }
    }

    /// 這台的 `PendingMemberRecordCleanup`（per-device key，切到這台再讀）。
    func queuedCleanups(on device: TimeTravelDevice) async -> [PendingMemberRecordCleanup.Entry] {
        await switchTo(device)
        return PendingMemberRecordCleanup.entries()
    }

    /// 骨架自測與情境用：伺服器上這個 Apple ID 的成員記錄（沒有＝nil）。
    func memberRecordOnServer() async -> MemberRecordDTO? {
        await gateway.memberRecords[memberRecordName]
    }

    /// 記錄上 activation 的裝置代號（沒有記錄或沒有 activation＝空）。
    func reviewedDeviceTags() async -> Set<String> {
        let record = await memberRecordOnServer()
        return Set(MemberActivation.decode(record?.activation)?.reviewedByDevice ?? [])
    }

    // MARK: G12：兄弟成員各自的裝置識別碼

    /// `bringUp` 的版本：成員（B1）用自己的裝置識別碼 `deviceId` 完成 §6 與允許。
    /// 以前的劇本裡兄弟成員共用行程的識別碼，成員路線算出來的代號是同一個，離開時「自己的代號」會連對方一起摘掉。
    func bringUpWithMemberDeviceId(_ deviceId: String, kidStars: Int = 10) async throws -> TimeTravelPair {
        let p = try await stageA(kidStars: kidStars)
        assignDeviceId(deviceId, to: p.member)
        try await activateMember(p)
        try await approveMember(p)
        return p
    }

    /// 同一個 Apple ID 的另一台成員（B2），用自己的裝置識別碼完成 §6.4（第二台）並跑一輪。
    /// **不傳** `deviceTag` 給 `memberActivation`：讓它取這台服務自己的 `memberDeviceTag`（＝`deviceId` 算出來的代號），
    /// 和成員路線判斷「這台檢視過沒」用的是同一個。
    func joinDistinctSibling(of p: TimeTravelPair, deviceId: String) async throws -> TimeTravelDevice {
        let sibling = try await joinSiblingOfMember(mirrorOf: p.member, seed: p.seed)
        assignDeviceId(deviceId, to: sibling)
        let review = try await memberActivation(on: sibling, expecting: .secondDevice, keep: true)
        XCTAssertEqual(review.phase, .activated, "前置：\(sibling.label) §6.4 完成（\(review.diagnostic ?? "-")）")
        try await round(sibling, "\(sibling.label) 第一輪")
        return sibling
    }

    /// `deviceId` 在成員記錄上的代號（`MemberActivation.deviceTag`）。
    func deviceTag(of deviceId: String) -> String { MemberActivation.deviceTag(deviceId) }
}
