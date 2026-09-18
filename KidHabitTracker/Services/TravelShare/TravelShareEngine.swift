// STUB — 合併時以 E 的版本為準
//
// 1.16 PR2-U：同步引擎的 STUB。簽名與 E 的 actor 完全一致，但方法只更新
// TravelShareStatus.shared 的假狀態，不碰 CloudKit（模擬器與單元測試都安全）。
// 假狀態規則：
// * 只在 phase 為 idle／disabled 時改動 phase——DEBUG 截圖鉤子
//   （-screenshotTravelShare=waiting|syncing|error）設好的狀態不會被覆蓋。
// * 參與者是假清單：owner 看到自己＋一位已加入的家長；participant 看到建立者＋自己。
import Foundation

actor TravelShareEngine {
    static let shared = TravelShareEngine()

    /// 假參與者清單（owner 視角的「另一位家長」被移除後就消失）。
    private var removedParticipantIds: Set<String> = []

    init() {}

    /// 觸發一輪同步（STUB：啟用時記一次「最後同步」時間並回到 idle）。
    func syncNow(reason: TravelShareSyncReason) async {
        let enabled = TravelShareSettings.isEnabled
        await MainActor.run {
            let status = TravelShareStatus.shared
            switch status.phase {
            case .idle, .disabled:
                status.phase = enabled ? .idle : .disabled
                if enabled { status.lastSyncAt = Date() }
            case .waitingForOwner, .syncing, .error:
                // 截圖鉤子設的狀態：保留。
                break
            }
        }
    }

    /// 設定開關切換（STUB：只切 phase）。
    func setEnabled(_ enabled: Bool) async {
        await MainActor.run {
            let status = TravelShareStatus.shared
            if !enabled {
                status.phase = .disabled
            } else if status.phase == .disabled {
                status.phase = .idle
            }
        }
    }

    /// 目前共享的參與者（STUB：依角色回假清單；role none → 空）。
    func participants() async -> [TravelShareParticipant] {
        let role = await MainActor.run { TravelShareStatus.shared.role }
        let all: [TravelShareParticipant]
        switch role {
        case .none:
            all = []
        case .owner:
            all = [
                TravelShareParticipant(id: "stub-owner-me", isOwner: true, isMe: true,
                                       acceptanceStatus: "accepted", permission: "readWrite"),
                TravelShareParticipant(id: "stub-other-parent", isOwner: false, isMe: false,
                                       acceptanceStatus: "accepted", permission: "readWrite"),
            ]
        case .participant:
            all = [
                TravelShareParticipant(id: "stub-owner-other", isOwner: true, isMe: false,
                                       acceptanceStatus: "accepted", permission: "readWrite"),
                TravelShareParticipant(id: "stub-me", isOwner: false, isMe: true,
                                       acceptanceStatus: "accepted", permission: "readWrite"),
            ]
        }
        let visible = all.filter { !removedParticipantIds.contains($0.id) }
        let count = visible.count
        await MainActor.run { TravelShareStatus.shared.participantCount = count }
        return visible
    }

    /// owner 移除一位參與者（STUB：從假清單拿掉）。
    func removeParticipant(id: String) async throws {
        removedParticipantIds.insert(id)
        _ = await participants()
    }

    /// 「刪除所有資料」：owner 刪整個 zone（zoneNotFound 視為成功）；STUB 只清狀態。
    func wipeSharedZoneIfOwner() async throws {
        removedParticipantIds = []
        await MainActor.run {
            let status = TravelShareStatus.shared
            status.role = .none
            status.participantCount = 0
            status.lastSyncAt = nil
            status.pendingUploadCount = 0
            status.pendingDownloadCount = 0
            status.phase = TravelShareSettings.isEnabled ? .idle : .disabled
        }
    }

    /// 換家庭代碼：本機 engine state 作廢（STUB：清狀態）。
    func resetState() async {
        removedParticipantIds = []
        await MainActor.run {
            let status = TravelShareStatus.shared
            status.role = .none
            status.participantCount = 0
            status.lastSyncAt = nil
            status.pendingUploadCount = 0
            status.pendingDownloadCount = 0
            status.phase = TravelShareSettings.isEnabled ? .idle : .disabled
        }
    }
}
