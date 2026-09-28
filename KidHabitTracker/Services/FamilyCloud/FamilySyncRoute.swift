import Foundation

// MARK: - 角色分流（SYNC_1.17_SPEC.md §2.2）
//
// 純函式，沒有副作用。**第一行 `guard effectiveOn else { return .legacy }` 就是
// 整個第 3 個 PR 的鐵則**：開關關閉時永遠走 1.16 的路徑，其餘參數怎麼組合都一樣。
// `FamilySyncRouteTests` 用 27 組窮舉把這件事變成機器可驗證的證明。
//
// PR3 的接線方式：`performSync` 算出 route 只用來寫診斷 log，**不分流**；
// 真正的成員路線／建立者路線在 PR5／PR6a。

enum FamilySyncRoute: Sendable, Equatable {

    /// 1.16 行為：讀 family-<code>、合併、條件寫回，被拒就顯示 3d55e5b 的中性說明。
    case legacy
    /// 建立者路線（§3.2）：寫 family-<code>。
    case creator
    /// 成員路線（§3.1）：只寫 family-<code>-m-<自己>，完全不碰 family-<code>。
    case member
    /// 釘選的建立者和記錄目前的建立者不一致 → 停止雙向（行為同 1.16），設定頁顯示診斷。
    case haltedPinMismatch
    /// 拿不到自己的 userRecordName → 這一輪什麼都不寫。
    case waitingForIdentity
    /// 還沒釘住建立者 → 先讀一次 family-<code> 由 `pinCreator` 釘住，這一輪不寫成員記錄。
    case waitingForPin

    /// - Parameters:
    ///   - effectiveOn: `AppConfigSwitch.effectiveOn` 的結果（全家雙向狀態）。
    ///   - pinnedCreator: `FamilyCreatorPin.pinned(code:)`，實名。
    ///   - recordCreatorResolved: family-<code> 的 `creatorUserRecordName` **解析後**的值
    ///     （`__defaultOwner__` 已經用 `AppleIDRelation.resolvedName` 換成這台的實名）。
    ///   - me: 這台的 userRecordName。
    ///
    /// 同一個 Apple ID 的第二台裝置用代碼加入時 `familyRole` 是 member，但它會走
    /// **建立者路線**——9/19 事故就是這種組合，所以一律看釘住的建立者，不看 familyRole。
    static func decide(
        effectiveOn: Bool,
        pinnedCreator: String?,
        recordCreatorResolved: String?,
        me: String?
    ) -> FamilySyncRoute {
        guard effectiveOn else { return .legacy }
        guard let me, !me.isEmpty else { return .waitingForIdentity }
        guard let pinnedCreator, !pinnedCreator.isEmpty else { return .waitingForPin }
        let iAmPinned = (pinnedCreator == me)
        let iAmRecordCreator = (recordCreatorResolved == me)
        switch (iAmPinned, iAmRecordCreator) {
        case (true, true):   return .creator
        case (false, false): return .member
        default:             return .haltedPinMismatch
        }
    }

    /// 用代碼加入的成員在等建立家庭的那支手機（規格 §8 混版本矩陣「1.16 建立者＋1.17 成員、開關開」）：
    /// 遠端開關已經由新鮮而且驗證過的 AppConfig 打開（這一輪算出來要寫進 extSyncState 的是「開」），
    /// 家庭記錄上卻還沒有 extSyncState——建立家庭的那支手機還是 1.16，或已經更新、但開關打開之後
    /// 還沒同步過——而這台照身分會走成員路線。
    ///
    /// 成員不會因為自己讀到 AppConfig＝1 就自行開啟（§7.3「開啟要一致」），所以這時這台照 1.16 路線同步、
    /// 寫回被拒。沒有這個判斷的話，設定頁只有 1.16 的中性說明，看不出要去更新（或打開）建立家庭的那支手機。
    ///
    /// 純函式、不多問身分：`me`、釘住的建立者、記錄的建立者都是 state-only 判斷本來就拿到的。
    /// `stateWrite?.on == true` 是前提，所以開關從沒開過的家庭（AppConfig 是關、讀不到、過期、
    /// 這台低於 minBuild）一律是 false；同一個 Apple ID 的裝置（會走建立者路線）也是 false。
    static func memberAwaitsCreatorSwitchOn(
        effectiveOn: Bool,
        recordSyncState: ExtSyncState?,
        stateWrite: ExtSyncState?,
        pinnedCreator: String?,
        recordCreatorResolved: String?,
        me: String?
    ) -> Bool {
        guard !effectiveOn, recordSyncState == nil, stateWrite?.on == true else { return false }
        return decide(effectiveOn: true, pinnedCreator: pinnedCreator,
                      recordCreatorResolved: recordCreatorResolved, me: me) == .member
    }

    /// 這個路線會不會走 1.17 的新路徑（寫成員記錄、記星星事件）。
    /// `.legacy` 一定是 false——PR3 的所有行為保證都靠這一點。
    var usesMemberSyncPaths: Bool {
        switch self {
        case .legacy, .waitingForIdentity, .waitingForPin, .haltedPinMismatch: return false
        case .creator, .member: return true
        }
    }

    /// 診斷 log 用的短代號（不含任何 Apple ID 或家庭代碼）。
    var diagnosticName: String {
        switch self {
        case .legacy: return "legacy"
        case .creator: return "creator"
        case .member: return "member"
        case .haltedPinMismatch: return "halted-pin-mismatch"
        case .waitingForIdentity: return "waiting-for-identity"
        case .waitingForPin: return "waiting-for-pin"
        }
    }
}
