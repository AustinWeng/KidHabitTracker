import Foundation
import CoreData

// MARK: - WP1 item 5：首次啟動先等 iCloud 匯入（審查 snapshot A5／mirror A2／destructive A8）
//
// 同一個 Apple ID 的新裝置（或重裝 App）第一次開啟時，私有庫鏡射還沒把資料匯入，
// families 是空的——以前直接進 Onboarding，使用者照畫面「建立新家庭」或「加入家庭」後，
// 鏡射稍後帶回原本的家庭，store 裡就有兩個 Family，並經鏡射擴散到所有同 Apple ID 的裝置。
//
//   冷啟動、store 空、主 store 以 .automatic 鏡射中、已登入 iCloud、同步開著
//     │
//     ▼  ICloudImportWaitingView「正在從 iCloud 載入你的資料…」
//     ├─ 鏡射事件：第一次匯入做完 ──► 有資料 → 重建 ContentView（@Query 重新抓）→「誰在使用？」
//     │                             └► 沒資料 → Onboarding
//     ├─ 鏡射設定／匯入失敗 ─────────► Onboarding＋一行說明
//     └─ 逾時（timeout 秒）──────────► Onboarding＋一行說明
//
// 另外修 @Query 在鏡射匯入後沒有刷新（救援時實測：資料匯入後畫面停在 Onboarding，重開
// 才出現）：store 空的期間收到 NSPersistentStoreRemoteChange 或匯入完成事件，就直接問
// store 有沒有 Family；有而畫面上的 @Query 還是空的，就請 App 重建 ContentView。
enum ICloudImportGate {

    /// 最多等多久（秒）。初次匯入通常幾秒內完成；照片多、網路慢時可能要更久。
    static let timeout: TimeInterval = 45

    /// 容器工廠寫：主 store 這次是不是以 `.automatic`（私有庫鏡射）開起來的。
    static let mirroringActiveKey = "ModelContainerMirroringActive"

    enum Phase: Equatable, Sendable {
        /// 還沒開始，或這次啟動不需要等（store 不是空的、沒有鏡射、未登入、同步關閉）。
        case idle
        case waiting
        /// 第一次匯入做完（成功）。
        case importFinished
        /// 逾時、或鏡射設定／匯入失敗：Onboarding 加一行說明。
        case gaveUp
    }

    /// 冷啟動要不要先等 iCloud 匯入，再決定顯示 Onboarding。
    static func shouldWait(
        storeIsEmpty: Bool,
        mirroringActive: Bool,
        isICloudSignedIn: Bool,
        iCloudSyncEnabled: Bool,
        isScreenshotOrTest: Bool
    ) -> Bool {
        storeIsEmpty && mirroringActive && isICloudSignedIn && iCloudSyncEnabled && !isScreenshotOrTest
    }

    enum EventKind: Equatable, Sendable {
        case setup
        case importing
        case export
        case other

        init(_ type: NSPersistentCloudKitContainer.EventType) {
            switch type {
            case .setup: self = .setup
            case .import: self = .importing
            case .export: self = .export
            @unknown default: self = .other
            }
        }
    }

    /// 一個鏡射事件會讓等待結束成什麼狀態（nil＝繼續等）。事件開始與結束各發一次，只看結束的。
    static func phaseAfter(event kind: EventKind, finished: Bool, succeeded: Bool) -> Phase? {
        guard finished else { return nil }
        switch kind {
        case .importing:
            return succeeded ? .importFinished : .gaveUp
        case .setup:
            // 設定失敗（帳號暫時不可用等）＝不會有匯入了。
            return succeeded ? nil : .gaveUp
        case .export, .other:
            return nil
        }
    }

    /// 放棄等待後 Onboarding 上的說明。
    static var gaveUpNote: String {
        String(localized: "還沒從 iCloud 找到這個 Apple ID 的資料。如果你在其他裝置用過點點任務，請確認網路連線後稍等，資料出現時畫面會自動切換；在那之前建立新家庭，之後可能會出現兩個家庭。")
    }
}
