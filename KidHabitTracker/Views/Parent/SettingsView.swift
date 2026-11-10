import SwiftUI
import Combine
import SwiftData
import UserNotifications

    enum ActiveSheet: Identifiable {
        case changePIN
        /// Post-join mandatory PIN setup (S2.1.1): no current-PIN step, no
        /// cancel, not swipe-dismissable.
        case forcedSetPIN
        case addChild
        case editChild(UserProfile)
        case editParent(UserProfile)
        case editLevel(LevelDefinition)
        case termsOfUse
        case fontsLicense
        /// 1.16 家庭刪除修正：PIN 驗證帶著要做的刪除動作（刪除整個家庭／只清這台／離開）。
        case verifyDeletePIN(FamilyDeletionAction)
        /// 1.16（R2）：刪除整個家庭——輸入家庭代碼確認。
        case deleteWholeFamily
        /// 1.16 旅行共享：開關第一次打開時的一次性說明卡（N 張／約 X MB）。
        case travelShareIntro(photoCount: Int, megabytes: Int)

        var id: String {
            switch self {
            case .changePIN: return "changePIN"
            case .forcedSetPIN: return "forcedSetPIN"
            case .addChild: return "addChild"
            case .editChild(let p): return "editChild-\(p.id)"
            case .editParent(let p): return "editParent-\(p.id)"
            case .editLevel(let l): return "editLevel-\(l.id)"
            case .termsOfUse: return "termsOfUse"
            case .fontsLicense: return "fontsLicense"
            case .verifyDeletePIN(let action): return "verifyDeletePIN-\(action.rawValue)"
            case .deleteWholeFamily: return "deleteWholeFamily"
            case .travelShareIntro: return "travelShareIntro"
            }
        }
    }

/// 刪除整個家庭撤回／確認後的提示（SettingsView）。
struct WholeFamilyDeletionInfo: Identifiable, Equatable {
    let id = UUID()
    let message: String
    /// 家庭已從雲端刪除、撤回不了：給「保留這台的資料／刪除這台的資料」兩個選項。
    /// 第四輪審查：以前唯一的「好」會直接刪本機（經鏡射傳到同 Apple ID 的其他裝置），
    /// 使用者選的卻是「取消刪除」。
    let offersKeepOrDeleteLocal: Bool
}

struct SettingsView: View {
    /// Hosted Privacy Policy URL (also set in App Store Connect metadata).
    static let privacyPolicyURL = URL(string: "https://austinweng.github.io/diandian/privacy/")!

    @Environment(AppState.self) private var appState
    /// 1.17.0 (2) 起各區塊 struct 自己讀 `\.doodleTheme`／`\.parentUIStyle`；父層留著這兩個訂閱，
    /// 只是讓調色盤／風格切換時父層的重畫時機和拆之前一樣（body 本身已不讀它們）。
    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.modelContext) private var modelContext
    @Query private var allProfiles: [UserProfile]
    @Query private var families: [Family]

    @State private var activeSheet: ActiveSheet?
    @State private var showDeleteConfirm = false
    @State private var childToDelete: UserProfile?
    /// WP2：另一台裝置刪除、等家長在總覽決定的小孩先隱藏（PendingChildDeletions）。
    @AppStorage(PendingChildDeletions.key) private var pendingChildDeletionsRaw = ""
    /// Drives the 已封存 push (replaces the plain NavigationLink row so the
    /// row itself can be a doodle card).
    @State private var showArchivedItems = false
    /// 1.11 匯出批：日記備份頁的 push（同 showArchivedItems 的 state-driven hop）。
    @State private var showDiaryExport = false
    @State private var notificationsEnabled = false
    // 提醒時間的 @AppStorage（reminderHour／reminderMinute）1.17.0 (2) 起搬到
    // SettingsNotificationSection（只有它讀寫）。
    @State private var iCloudAvailable = false
    @State private var saveError: String?
    @AppStorage(TravelShareSettings.iCloudSyncKey) private var iCloudSyncEnabled = true
    @State private var showICloudRestartAlert = false
    /// 第四輪審查（稽核 mirror A3 fix (3)）：打開「啟用 iCloud 同步」前先確認。
    @State private var showEnableICloudConfirm = false
    @State private var showExporter = false
    @State private var exportData: Data?
    /// 1.17 §3.5：離開／清除這台時，outbox 裡送不出去的星星變動筆數（nil＝沒有要問）。
    @State private var unsentStarEvents: Int?
    /// 1.17 PR7（§3.4）：「家庭成員」頁的 push（同 showArchivedItems 的 state-driven hop）。
    @State private var showFamilyMembers = false
    // §7.3 隱藏選單（PR7 §4）：版本列連點計數在 SettingsAboutSection；兩段 sheet（PIN → 同步實驗室）在這裡。
    @State private var showSyncLabPIN = false
    @State private var showSyncLab = false
    /// 實測前必修第二輪（建議二）：同步卡上［清除開關覆寫］的家長 PIN。
    @State private var showClearOverridePIN = false
    /// 1.17 PR7（§3.5）：「已被移出（保留離線副本）」列重新打開全螢幕頁。
    @State private var showRemovedPage = false
    /// 1.17 PR7 驗收必修 4（§6.2 第 1 步）：「資料管理 → 雙向同步前的備份」的推頁與清單
    /// （目錄列舉改成事件驅動：onAppear、同步完成、§6 檢視收起時各查一次）。
    @State private var showPreActivationBackups = false
    @State private var preActivationBackups: [PreActivationBackupEntry] = []
    /// 1.17 PR7 驗收必修 6（§4.7 最後一條）：最近 30 天寫過這個家庭的舊版裝置（建立者路線）。
    @State private var legacyWriters: [LegacyOverwriteStore.Writer] = []
    /// 1.17 PR7（B5-5）：「最近刪除」入口的檔案存在性改成事件驅動——原本是 computed
    /// property，每次 body 重繪都 stat 一次檔案；改在 onAppear 與同步完成時各查一次。
    @State private var hasRecentDeletions = false
    /// 家長已經在上面那個確認頁按過「仍要清除」。
    @State private var memberDepartureConfirmed = false
    /// 1.17.1 第二輪（H3）：建立者「只清除這台」前，送一次之後還沒發布的星星變動與刪除紀錄（非 nil＝要確認）。
    @State private var creatorUnpublished: MemberDeparture.CreatorReadiness?
    /// 1.17.3（審查 P3-7 的文案）：上面兩個確認框出現時，雙向同步是不是暫停中（開關關閉）——是的話不說「先連上網路再試」。
    @State private var departureWhileTwoWayPaused = false
    @State private var lastSyncCheck: Date?
    @State private var syncDiagnostics: CloudKitSharingService.SyncDiagnostics?
    @State private var isCheckingSync = false
    /// 1.16 搬遷 PR：主 store 的 1.15 舊旅行列刪不掉時的錯誤（LegacyTravelMigration
    /// 寫進 UserDefaults）。實機 TestFlight 沒接 Xcode，只 print 等於沒回報——隱私承諾
    /// （「刪除所有資料」刪不到主 store 殘留的照片 blob）會一直破著而沒人知道。
    @State private var legacyCleanupError: String?
    @State private var isRetryingLegacyCleanup = false
    @State private var showImporter = false
    @State private var importError: String?
    /// 1.12.1 (3)：加入代碼的錯誤改用當場 alert 呈現。先前借用 importError
    /// 顯示在頁面更下方的「資料管理」區塊，使用者看起來就是「沒反應」。
    @State private var joinErrorAlert: String?
    @State private var pendingImportSnapshot: FamilySnapshotData?
    @State private var showImportConfirm = false
    /// Join flow only: the fetched-but-not-yet-confirmed family code. Written
    /// into `familyCode` only after the user confirms AND the snapshot merges
    /// successfully — persisting it any earlier means a cancelled join leaves
    /// this device pointed at the other family, so the next sync() would
    /// write our data into *their* cloud record.
    @State private var pendingJoinCode: String?
    @AppStorage("familyCode") private var familyCode: String = ""
    /// WP1 item 4：「家庭代碼遺失」卡的「輸入原本的家庭代碼」（設定頁唯一的加入入口）。
    @State private var showJoinAlert = false
    @State private var joinCode = ""
    /// WP1 item 6：本機已有家庭時不能直接加入別的家庭（會把兩個家庭合併），要先離開。
    @State private var showLeaveFirstAlert = false
    /// WP1 item 4：「建立新的家庭代碼」的確認。
    @State private var showNewCodeConfirm = false
    @State private var isDeletingAll = false
    /// 1.16：「刪除整個家庭」沒做完時的狀態與選項（進行中紀錄存在
    /// WholeFamilyDeletionJournal，代碼在開始時就先清掉以擋同步復活家庭）。
    @State private var wholeFamilyDeletionFailure: WholeFamilyDeletionFailure?
    @State private var restoreResultMessage: String?
    private let syncService = CloudKitSyncService.shared

    // 1.16 家庭刪除修正（FAMILY_DELETE_1.16_SPEC）：角色決定刪除入口（R1／R2）。
    @AppStorage(FamilyRoleStore.key) private var familyRoleRaw: String = ""
    /// 離開家庭時為了保護同 Apple ID 的其他裝置而關掉 iCloud 同步（R3）：iCloud 區塊說明原因。
    @AppStorage(DeviceLocalWipe.iCloudOffNoticeKey) private var iCloudOffAfterLeaving = false
    /// 查完 Apple ID 關係後的「只清這台／離開」確認（文案依 Apple ID 關係而不同）。
    @State private var deviceClearPlan: DeviceClearPlan?
    /// PIN 驗證後查 Apple ID 關係的那一兩秒。
    @State private var isPreparingDeviceClear = false
    /// 刪除整個家庭被擋下的原因（不是建立者的 Apple ID、store 裡混了別的家庭）。
    @State private var wholeFamilyBlockedReason: String?
    /// 刪除整個家庭的撤回／確認結果提示；`offersKeepOrDeleteLocal`＝家庭已從雲端刪除，
    /// 由使用者選保留或刪除這台的資料。
    @State private var wholeFamilyDeletionInfo: WholeFamilyDeletionInfo?
    /// 雲端比對出的 Apple ID 關係（R1 推定用）：**只在這次畫面有效、不寫回**——Apple ID
    /// 會變，寫回後切回原帳號就永遠失去刪除入口。
    @State private var inferredCreatorRelation: AppleIDRelation?

    // 1.16 旅行回憶家庭共享（PR2-U）：兩個子開關走契約的 UserDefaults key
    //（TravelShareSettings；缺值＝開／只 Wi-Fi），「共享狀態」列 push 詳情頁。
    // 1.17.0 (2)：讀寫都在 SettingsSyncSection／SettingsSheetContent 各自的 @AppStorage（同 key）；
    // 父層這三個只剩訂閱（值變動時父層跟著重畫，和拆之前一樣），body 已不讀它們。
    @AppStorage(TravelShareSettings.enabledKey) private var travelShareEnabled = true
    @AppStorage(TravelShareSettings.allowsCellularKey) private var travelShareAllowsCellular = false
    /// 說明卡旗標（決策 (a)）：確認前「共享狀態」列點下去先彈說明卡，不 push 詳情頁。
    @AppStorage(TravelShareSettings.introShownKey) private var travelShareIntroShown = false
    @State private var showTravelShareDetail = false
    /// 刪除所有資料：owner 刪共享 zone 失敗的原因（阻止本機刪除並提示，比照私有 zone）。
    @State private var travelShareDeleteError: String?
    /// 1.17 §5.3：「最近刪除（30 天）」的推頁（模型在按下入口時建，截圖掛鉤用假資料）。
    @State private var showRecentDeletions = false
    @State private var recentDeletionsModel: RecentDeletionsModel?

    private var family: Family? { families.primary }

    /// 這台裝置在家庭裡的角色（R1）。沒有標記時只用本機痕跡推（雲端的 Apple ID 比對
    /// 在 resolveFamilyRoleIfNeeded 非同步補上並寫回），推不出就是 unknown。
    private var effectiveRole: EffectiveFamilyRole {
        FamilyRolePolicy.resolve(
            stored: FamilyRole(rawValue: familyRoleRaw),
            hasPendingJoinPINSetup: UserDefaults.standard.bool(forKey: FamilyRoleStore.needsPINSetupAfterJoinKey),
            creatorRelation: inferredCreatorRelation
        ).role
    }

    /// WP1：沒有家庭代碼（遺失、或保留資料離開了家庭）時只剩清除這台；刪除進行中代碼雖然
    /// 先清掉了，入口照舊（beginDeletion 會先導回沒做完的刪除）。
    private var hasFamilyCodeForDeletion: Bool {
        !familyCode.isEmpty || isDeletingAll || WholeFamilyDeletionJournal.pending() != nil
    }

    private var deletionOptions: FamilyDeletionOptions {
        .forRole(effectiveRole, hasFamilyCode: hasFamilyCodeForDeletion)
    }

    /// 1.17：和其他列出小孩的畫面同一個順序（`sortedInFamilyOrder`；每天提醒的名字也照這個順序）。
    /// 1.17.4：不屬於任何家庭的列（重複資料合併後等第二階段刪除的空列）不列。
    /// 1.17.6（D-Q-2）：同 id 多列只列一次（`liveChildren`），不會出現兩個同名小孩、刪到非主家庭那一份。
    private var children: [UserProfile] {
        allProfiles.liveChildren.excludingPendingDeletion(pendingChildDeletionsRaw)
            .sortedInFamilyOrder()
    }

    /// 獎勵設定開關的副作用（退／補今天全勤）沿用 1.17.5 的逐列口徑：同 id 的每一列都處理。
    /// 1.17.6 沒有收斂這裡——收斂會漏掉同 id 另一列，屬行為改變（掃描測試豁免）。
    private var rewardChildren: [UserProfile] {
        allProfiles.filter { $0.role == .child && $0.family != nil } // 1.17.6 豁免：獎勵設定副作用逐列處理
            .excludingPendingDeletion(pendingChildDeletionsRaw)
            .sortedInFamilyOrder()
    }

    private var parents: [UserProfile] {
        allProfiles.filter { $0.role == .parent }
    }

    // Bindings for the message-carrying alerts, hoisted out of `body` — the
    // inline Binding(get:set:) closures pushed the modifier chain past what
    // the type-checker can handle in reasonable time.
    private var saveErrorAlertBinding: Binding<Bool> {
        Binding(
            get: { saveError != nil },
            set: { if !$0 { saveError = nil } }
        )
    }

    private var restoreResultAlertBinding: Binding<Bool> {
        Binding(
            get: { restoreResultMessage != nil },
            set: { if !$0 { restoreResultMessage = nil } }
        )
    }

    /// 「雲端資料刪除失敗」括號內的原因：旅行共享 zone 刪不掉優先點名，
    /// 否則沿用家庭同步的錯誤，再退回通用文案。
    private var cloudDeleteFailureDetail: String {
        if let travelShareDeleteError {
            return String(localized: "旅行照片：\(travelShareDeleteError)")
        }
        if !CloudKitSyncService.isICloudSignedIn {
            return String(localized: "這台裝置沒有登入 iCloud")
        }
        return syncService.syncError ?? String(localized: "網路或 iCloud 暫時無法連線")
    }

    // The modifier stack is split into layers (each a separate computed
    // property) so the type-checker verifies each chain independently — the
    // single flat chain blew its time budget once S2 added more alerts
    // (known pre-existing risk in this file).
    var body: some View {
        NavigationStack {
            listWithFilePorts
                .onAppear(perform: handleOnAppear)
                // 雙向開啟 G1：總覽的「有裝置想同步修改」橫幅 → 這一頁推「家庭成員」。設定頁可能在切過來之前就建好了
                // （iOS 27 的 TabView），也可能切過來才建，所以 `initial: true`。開關關閉時橫幅不出現，旗標永遠是 false。
                .onChange(of: appState.pendingFamilyMembersPush, initial: true) { _, pending in
                    guard pending else { return }
                    appState.pendingFamilyMembersPush = false
                    showFamilyMembers = true
                }
        }
    }

    /// Layer 3: file export/import + import/join alerts.
    private var listWithFilePorts: some View {
        listWithFamilyCodeAlerts
            .fileExporter(
                isPresented: $showExporter,
                document: exportData.map { FamilyExportDocument(data: $0) },
                contentType: .json,
                defaultFilename: String(localized: "點點任務匯出")
            ) { _ in
                exportData = nil
            }
            .fileImporter(
                isPresented: $showImporter,
                allowedContentTypes: [.json],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    if let url = urls.first { importFamilyData(from: url) }
                case .failure(let error):
                    importError = String(localized: "無法開啟檔案：\(error.localizedDescription)")
                }
            }
            .alert(importConfirmTitle, isPresented: $showImportConfirm) {
                Button("取消", role: .cancel) {
                    pendingImportSnapshot = nil
                    // Cancelled join: keep the original familyCode untouched.
                    pendingJoinCode = nil
                }
                Button(importConfirmButtonTitle) {
                    if let snapshot = pendingImportSnapshot {
                        applyImport(snapshot)
                        pendingImportSnapshot = nil
                    }
                }
            } message: {
                if let snapshot = pendingImportSnapshot {
                    // 1.17 交接項 (2)（SYNC_PR7_DESIGN.md §3.2）：已啟用事件記錄時補一句
                    // 「星星差異作為調整傳給全家、匯入後立刻同步一次」。開關關閉時
                    // `isRecording` 永遠 false，字面與 1.16 相同。Text 串接讓三段
                    // 各自查自己的本地化 key。
                    if let code = pendingJoinCode {
                        // WP1：設定頁的加入只剩「輸入原本的家庭代碼」——和原本的家庭重新連結。
                        Text("將這台裝置上的家庭和「\(snapshot.familyName)」（家庭代碼 \(code)）重新連結：兩邊的任務、星星與獎勵會合併，以較新的變更為準，之後照常和其他家人同步。")
                            + importSyncNoteText
                    } else {
                        Text("將把「\(snapshot.familyName)」的資料（匯出於 \(snapshot.exportedAt.formatted(date: .abbreviated, time: .shortened))）與現有資料合併：任務、星星與獎勵會以較新的變更為準，不會整批覆蓋。")
                            + importSyncNoteText
                    }
                }
            }
            .alert("恢復預設項目", isPresented: restoreResultAlertBinding) {
                Button("好", role: .cancel) { restoreResultMessage = nil }
            } message: {
                Text(restoreResultMessage ?? "")
            }
            .alert("輸入原本的家庭代碼", isPresented: $showJoinAlert) {
                TextField("家庭代碼（英大寫 + 數字）", text: $joinCode)
                    .autocorrectionDisabled()
                Button("重新連結") { performJoin() }
                Button("取消", role: .cancel) { joinCode = "" }
            } message: {
                Text("輸入這個家庭原本的家庭代碼（6–12 碼，可以在其他家人點點任務的「設定」裡找到），這台會和原本的家庭重新連結。")
            }
            .alert("無法加入家庭", isPresented: Binding(
                get: { joinErrorAlert != nil },
                set: { if !$0 { joinErrorAlert = nil } }
            )) {
                Button("好", role: .cancel) { joinErrorAlert = nil }
            } message: {
                Text(joinErrorAlert ?? "")
            }
    }

    /// Layer 2.5（WP1）：加入其他家庭前要先離開、建立新的家庭代碼的確認。
    private var listWithFamilyCodeAlerts: some View {
        listWithDataAlerts
            .alert("要先離開目前的家庭", isPresented: $showLeaveFirstAlert) {
                Button("好", role: .cancel) {}
            } message: {
                Text(Self.leaveFirstMessage(for: effectiveRole))
            }
            .alert("建立新的家庭代碼？", isPresented: $showNewCodeConfirm) {
                Button("取消", role: .cancel) {}
                Button("建立新的家庭代碼") { createNewFamilyCode() }
            } message: {
                Text(Self.newFamilyCodeMessage)
            }
    }

    /// 1.17 交接項 (2)：已啟用事件記錄時，匯入確認補「星星差異作為調整、立刻同步一次」。
    /// 開關關閉（1.16 家庭）時是空 Text，alert 字面與 1.16 相同。
    private var importSyncNoteText: Text {
        guard StarEventRecorder.shared.isRecording else { return Text(verbatim: "") }
        return Text(verbatim: "\n\n") + Text("匯入的星星差異會作為一筆調整傳給全家。匯入後會立刻同步一次。")
    }

    private var importConfirmTitle: String {
        pendingJoinCode == nil ? String(localized: "確認匯入") : String(localized: "重新連結原本的家庭")
    }

    private var importConfirmButtonTitle: String {
        pendingJoinCode == nil ? String(localized: "匯入並合併") : String(localized: "重新連結")
    }

    /// Layer 2: deletion / save / restart alerts.
    private var listWithDataAlerts: some View {
        listWithFamilyDeletionAlerts
            .alert("確定要刪除嗎？", isPresented: $showDeleteConfirm) {
                Button("取消", role: .cancel) {}
                Button("刪除", role: .destructive) {
                    if let child = childToDelete {
                        deleteChild(child)
                    }
                }
            } message: {
                if let child = childToDelete {
                    // 1.13：日記只存本機＋私有庫、不進家庭快照——刪小孩會 cascade
                    // 清光且另一台裝置沒有副本，警語必須點名並引導先備份。
                    // 1.17 PR7（§5.5 緩解 2）：成員路線才追加舊版裝置警語。開關從沒開過時
                    // isMemberRoute 是 false，字面與 1.16 相同；1.17.2 更正：開過再關時 role 仍是
                    // member、照樣追加——關閉期間的刪除標記留在本機，重新開啟後會經成員記錄送出，
                    // 警語仍然成立（多一段提醒，不會多問、也不會擋）。
                    Text(Self.deleteChildMessage(name: child.name,
                                                 memberRoute: MemberDeparture.isMemberRoute(code: familyCode)))
                }
            }
            .alert(
                wholeFamilyDeletionFailure?.title ?? "",
                isPresented: wholeFamilyDeletionFailureBinding,
                presenting: wholeFamilyDeletionFailure
            ) { failure in
                ForEach(failure.options, id: \.self) { option in
                    Button(failure.buttonTitle(for: option), role: Self.buttonRole(for: option, in: failure)) {
                        handleWholeFamilyDeletionOption(option, failure: failure)
                    }
                }
            } message: { failure in
                Text(failure.message(detail: cloudDeleteFailureDetail))
            }
            .alert("儲存失敗", isPresented: saveErrorAlertBinding) {
                Button("重試") {
                    do { try modelContext.save() } catch { saveError = error.localizedDescription }
                }
                Button("取消", role: .cancel) { saveError = nil }
            } message: {
                Text("儲存資料時發生錯誤，請重試。")
            }
            .alert("需要重新啟動", isPresented: $showICloudRestartAlert) {
                Button("好", role: .cancel) {}
            } message: {
                Text("iCloud 同步設定已更新，請重新啟動 App 讓變更生效。")
            }
            .alert("打開 iCloud 同步？", isPresented: $showEnableICloudConfirm) {
                Button("取消", role: .cancel) {}
                Button("打開") { iCloudSyncEnabled = true }
            } message: {
                Text(Self.enableICloudSyncMessage(offAfterLeaving: iCloudOffAfterLeaving))
            }
    }

    /// Layer 1.5（1.16 家庭刪除修正）：只清這台／離開的確認（文案依 Apple ID 關係與做法
    /// 而不同，見 DeviceClearPlan），以及刪除整個家庭被 CloudKit 拒絕的說明。
    private var listWithFamilyDeletionAlerts: some View {
        listWithSheet
            .alert(
                deviceClearPlan?.title ?? "",
                isPresented: deviceClearAlertBinding,
                presenting: deviceClearPlan
            ) { plan in
                Button("取消", role: .cancel) { deviceClearPlan = nil }
                Button(plan.confirmButtonTitle, role: .destructive) {
                    deviceClearPlan = nil
                    performDeviceClear(plan)
                }
            } message: { plan in
                Text(plan.message)
            }
            .alert("無法刪除整個家庭", isPresented: wholeFamilyBlockedBinding) {
                Button("好", role: .cancel) { wholeFamilyBlockedReason = nil }
            } message: {
                Text(wholeFamilyBlockedReason ?? "")
            }
            // 1.17 §3.5：離開／清除這台之前，outbox 裡還有星星變動送不出去時要家長確認。
            .alert("還有星星變動沒有傳回", isPresented: unsentStarEventsBinding) {
                Button("取消", role: .cancel) { unsentStarEvents = nil }
                Button("仍要清除", role: .destructive) {
                    unsentStarEvents = nil
                    memberDepartureConfirmed = true
                    armDeferredDeviceWipe()
                }
            } message: {
                Text(TwoWaySyncNoticeText.memberDepartureUnsent(unsentStarEvents ?? 0, paused: departureWhileTwoWayPaused))
            }
            // 1.17.1 第二輪（H3）：建立者裝置同一件事——outbox 與刪除紀錄還沒發布出去時要家長確認。
            .alert("還有變動沒有發布給家庭", isPresented: creatorUnpublishedBinding, presenting: creatorUnpublished) { _ in
                Button("取消", role: .cancel) { creatorUnpublished = nil }
                Button("仍要清除", role: .destructive) {
                    creatorUnpublished = nil
                    memberDepartureConfirmed = true
                    armDeferredDeviceWipe()
                }
            } message: { readiness in
                Text(TwoWaySyncNoticeText.creatorDepartureUnpublished(readiness, paused: departureWhileTwoWayPaused))
            }
            .alert(
                "刪除整個家庭",
                isPresented: wholeFamilyDeletionInfoBinding,
                presenting: wholeFamilyDeletionInfo
            ) { info in
                if info.offersKeepOrDeleteLocal {
                    // 第四輪審查：撤回時家庭已從雲端刪除——不再自動刪本機，由使用者選。
                    Button("保留這台的資料") {
                        wholeFamilyDeletionInfo = nil
                        keepLocalDataAfterCloudDeletion()
                    }
                    Button("刪除這台的資料", role: .destructive) {
                        wholeFamilyDeletionInfo = nil
                        finishLocalDeletionAfterCloudDeletion()
                    }
                } else {
                    Button("好", role: .cancel) { wholeFamilyDeletionInfo = nil }
                }
            } message: { info in
                Text(info.message)
            }
    }

    private var deviceClearAlertBinding: Binding<Bool> {
        Binding(
            get: { deviceClearPlan != nil },
            set: { if !$0 { deviceClearPlan = nil } }
        )
    }

    private var wholeFamilyDeletionFailureBinding: Binding<Bool> {
        Binding(
            get: { wholeFamilyDeletionFailure != nil },
            set: { if !$0 { wholeFamilyDeletionFailure = nil } }
        )
    }

    private var wholeFamilyBlockedBinding: Binding<Bool> {
        Binding(
            get: { wholeFamilyBlockedReason != nil },
            set: { if !$0 { wholeFamilyBlockedReason = nil } }
        )
    }

    /// 1.17.1 第二輪（H3）：建立者還有沒發布的變動時才出現。
    private var creatorUnpublishedBinding: Binding<Bool> {
        Binding(
            get: { creatorUnpublished != nil },
            set: { if !$0 { creatorUnpublished = nil } }
        )
    }

    /// 1.17 §3.5：還有送不出去的星星變動時才出現。
    private var unsentStarEventsBinding: Binding<Bool> {
        Binding(
            get: { unsentStarEvents != nil },
            set: { if !$0 { unsentStarEvents = nil } }
        )
    }

    private var wholeFamilyDeletionInfoBinding: Binding<Bool> {
        Binding(
            get: { wholeFamilyDeletionInfo != nil },
            set: { if !$0 { wholeFamilyDeletionInfo = nil } }
        )
    }

    /// Layer 1: the settings list itself + navigation chrome + sheet host.
    private var listWithSheet: some View {
        ScrollViewReader { scrollProxy in
        // 1.17.0 (2)：十個區塊各是獨立 struct（見檔尾「設定頁各區塊」）。這個 closure 只持有
        // 小 struct 值，不再把整頁的 view 值攤在自己的堆疊上——1.17.0 (1) 真機主執行緒 1 MB
        // 堆疊就是在這裡溢位。
        List {
            SettingsAppearanceSection()
            SettingsPINSection(activeSheet: $activeSheet)
            SettingsChildrenSection(
                children: children,
                activeSheet: $activeSheet,
                childToDelete: $childToDelete,
                showDeleteConfirm: $showDeleteConfirm
            )
            SettingsParentSection(
                familyCode: familyCode,
                isDeletingAll: isDeletingAll,
                parents: parents,
                hasRecentDeletions: hasRecentDeletions,
                activeSheet: $activeSheet,
                joinCode: $joinCode,
                showJoinAlert: $showJoinAlert,
                showNewCodeConfirm: $showNewCodeConfirm,
                showLeaveFirstAlert: $showLeaveFirstAlert,
                showClearOverridePIN: $showClearOverridePIN,
                showFamilyMembers: $showFamilyMembers,
                showRemovedPage: $showRemovedPage,
                showRecentDeletions: $showRecentDeletions,
                recentDeletionsModel: $recentDeletionsModel,
                syncAfterEdit: syncAfterEdit,
                openActivationReview: openActivationReview
            )
            SettingsLevelSection(levels: sortedLevels, activeSheet: $activeSheet)
            SettingsRewardSection(family: family, children: rewardChildren, allProfiles: allProfiles)
            SettingsNotificationSection(
                notificationsEnabled: $notificationsEnabled,
                childNames: reminderChildNames
            )
            SettingsSyncSection(
                iCloudAvailable: iCloudAvailable,
                isCheckingSync: isCheckingSync,
                lastSyncCheck: lastSyncCheck,
                syncDiagnostics: syncDiagnostics,
                legacyCleanupError: legacyCleanupError,
                isRetryingLegacyCleanup: isRetryingLegacyCleanup,
                legacyWriters: legacyWriters,
                familyCode: familyCode,
                effectiveRole: effectiveRole,
                showEnableICloudConfirm: $showEnableICloudConfirm,
                showICloudRestartAlert: $showICloudRestartAlert,
                showTravelShareDetail: $showTravelShareDetail,
                onRunSyncCheck: runSyncCheck,
                onRetryLegacyCleanup: retryLegacyTravelCleanup,
                onTravelShareToggle: handleTravelShareToggle,
                onPresentTravelShareIntro: presentTravelShareIntro
            )
            SettingsDataSection(
                importError: importError,
                preActivationBackups: preActivationBackups,
                showImporter: $showImporter,
                showDiaryExport: $showDiaryExport,
                showArchivedItems: $showArchivedItems,
                showPreActivationBackups: $showPreActivationBackups,
                onExport: exportFamilyData,
                onRestoreDefaults: restoreDefaultItems
            )
            SettingsAboutSection(
                deletionOptions: deletionOptions,
                effectiveRole: effectiveRole,
                hasFamilyCodeForDeletion: hasFamilyCodeForDeletion,
                isDeletingAll: isDeletingAll,
                isPreparingDeviceClear: isPreparingDeviceClear,
                activeSheet: $activeSheet,
                showSyncLabPIN: $showSyncLabPIN,
                onBeginDeletion: beginDeletion
            )
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background { DoodlePaperBackground() }
        .navigationTitle("設定")
        .navigationBarTitleDisplayMode(.inline)
        .parentToolbarBackground()
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                DoodleNavCircleButton(systemName: "house.fill", accessibility: String(localized: "回總覽")) {
                    appState.selectedParentTab = 0
                }
            }
            ToolbarItem(placement: .principal) {
                Text("設定")
                    .parentFont(.doodleTitle(20))
                    .parentInk()
            }
        }
        .parentTint()
        // S2.2.3 push destination (was a bare NavigationLink row; the doodle
        // card row keeps the same push behaviour via this state-driven hop).
        .navigationDestination(isPresented: $showArchivedItems) {
            ArchivedItemsView()
        }
        // 1.11 匯出批：日記備份頁。
        .navigationDestination(isPresented: $showDiaryExport) {
            DiaryExportView()
        }
        // 1.16 旅行共享：「共享狀態」列 → 參與者／重新同步／錯誤說明。
        .navigationDestination(isPresented: $showTravelShareDetail) {
            TravelShareDetailView()
        }
        // 1.17 §5.3：「最近刪除（30 天）」。
        .navigationDestination(isPresented: $showRecentDeletions) {
            if let recentDeletionsModel {
                RecentDeletionsView(model: recentDeletionsModel)
            }
        }
        // 1.17 PR7（§3.4）：「家庭成員」。
        .navigationDestination(isPresented: $showFamilyMembers) {
            FamilyMembersView()
        }
        // 1.17 PR7（§3.5）：被移出頁的重新進入（已按過保留離線副本）。
        .fullScreenCover(isPresented: $showRemovedPage) {
            RemovedFromFamilyView { showRemovedPage = false }
        }
        // 1.17 PR7 驗收必修 5（§6.2）：§6 檢視的全螢幕由 ParentTabView 呈現（自動跳出與這一頁的
        // 入口共用 `appState.showMemberActivationReview`，見 `openActivationReview`）。
        // 1.17 PR7 驗收必修 4（§6.2 第 1 步）：§6 啟用前的備份檔。
        .navigationDestination(isPresented: $showPreActivationBackups) {
            PreActivationBackupsView(entries: preActivationBackups)
        }
        // 1.17 PR7（B5-5）：入口的檔案存在性查詢改事件驅動（不再每次 body 重繪 stat 一次）。
        .onAppear { refreshRecentDeletionsRow() }
        .onChange(of: syncService.lastSyncTime) { _, _ in refreshRecentDeletionsRow() }
        // 備份檔在 §6 檢視完成時才寫出來：cover 收起時重查一次（成員路線不會動 lastSyncTime）。
        .onChange(of: appState.showMemberActivationReview) { _, showing in
            if !showing { refreshRecentDeletionsRow() }
        }
        #if DEBUG
        // Same hook family as DashboardView: "-screenshotScroll=bottom"
        // scrolls to the last settings card so simulator captures can verify
        // the lower half (simctl can screenshot but not scroll); "=sync"
        // centers the iCloud card (middle third). "-screenshotPush=archived"
        // / "=fonts" land on the archive page / fonts-license sheet, because
        // simctl can screenshot but not tap.
        .onAppear {
            let args = ProcessInfo.processInfo.arguments
            guard args.contains("-screenshotMode") else { return }
            if args.contains("-screenshotScroll=bottom") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    scrollProxy.scrollTo("settingsBottom", anchor: .bottom)
                }
            }
            // WP1：家庭代碼卡（含「家庭代碼遺失」）。
            if args.contains("-screenshotScroll=familyCode") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    scrollProxy.scrollTo("settingsFamilyCode", anchor: .top)
                }
            }
            if args.contains("-screenshotScroll=sync") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    scrollProxy.scrollTo("settingsSync", anchor: .center)
                }
            }
            // 1.16："=travelShare" bottoms the sharing-status row — en/ja copy is
            // longer and "=sync" (centered on the iCloud card) leaves that row
            // under the tab bar.
            if args.contains("-screenshotScroll=travelShare") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    scrollProxy.scrollTo("settingsTravelShare", anchor: .bottom)
                }
            }
            if args.contains("-screenshotPush=archived") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    showArchivedItems = true
                }
            }
            // 1.11 匯出批：日記備份頁截圖（simctl 可截圖但不能點）。
            if args.contains("-screenshotPush=diaryExport") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    showDiaryExport = true
                }
            }
            // 1.17 §5.3：「最近刪除」清單（六種列狀態的假資料，不碰檔案）。
            if args.contains("-screenshotPush=recentDeletions") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    recentDeletionsModel = RecentDeletionsModel.demo(code: "DEMO01",
                                                                     device: CloudKitSyncService.localDeviceIdentifier)
                    showRecentDeletions = true
                }
            }
            if args.contains("-screenshotPush=fonts") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    activeSheet = .fontsLicense
                }
            }
            // 1.17 PR7（§3.4）：「家庭成員」頁（名單假資料：等待允許＋已允許＋記錄已不在＋已移除）。
            if args.contains("-screenshotPush=familyMembers") {
                let now = Date()
                syncService.creatorRoster = FamilyRosterPayload(members: [
                    .init(memberId: "member-demo-pending", recordName: "demo-pending",
                          label: String(localized: "媽媽的 iPhone"), status: MemberRosterStatus.pending,
                          firstSeenAt: now.addingTimeInterval(-3_600)),
                    .init(memberId: "member-demo-active", recordName: "demo-active",
                          label: "iPad mini", status: MemberRosterStatus.active,
                          firstSeenAt: now.addingTimeInterval(-12 * 86_400),
                          decidedAt: now.addingTimeInterval(-12 * 86_400),
                          lastMergedAt: now.addingTimeInterval(-7_200),
                          lastSeenAt: now.addingTimeInterval(-1_800)),
                    .init(memberId: "member-demo-missing", recordName: "demo-missing",
                          label: "iPhone 12", status: MemberRosterStatus.active,
                          firstSeenAt: now.addingTimeInterval(-45 * 86_400),
                          decidedAt: now.addingTimeInterval(-45 * 86_400),
                          lastMergedAt: now.addingTimeInterval(-35 * 86_400),
                          lastSeenAt: now.addingTimeInterval(-35 * 86_400),
                          missingSince: now.addingTimeInterval(-2 * 86_400)),
                    .init(memberId: "member-demo-removed", recordName: "demo-removed",
                          label: "iPad Air", status: MemberRosterStatus.removed,
                          firstSeenAt: now.addingTimeInterval(-60 * 86_400),
                          decidedAt: now.addingTimeInterval(-5 * 86_400))
                ])
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    showFamilyMembers = true
                }
            }
            // 雙向開啟 WP-Q：同步實驗室（正式入口要連點版本列＋家長 PIN，simctl 點不到；512 KB 堆疊閘門用）。
            if args.contains("-screenshotPush=syncLab") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    showSyncLab = true
                }
            }
            // 1.17 PR7（§1.2）：成員端「等待允許」狀態卡（取景搭配 -screenshotScroll=sync）。
            if args.contains("-screenshotMemberWaiting") {
                syncService.memberRosterStatus = MemberRosterStatus.pending
            }
            // 1.17 PR7 修正（§7.3 S12）：成員端「雙向同步暫停中，有 N 筆暫停傳回」
            // （-screenshotMemberPaused=N，取景搭配 -screenshotScroll=familyCode）。
            if let arg = args.first(where: { $0.hasPrefix("-screenshotMemberPaused=") }),
               let onHold = Int(arg.dropFirst("-screenshotMemberPaused=".count)) {
                syncService.memberPausedStarEvents = onHold
            }
            // 1.17 PR7 驗收必修 3／6：成員端——暱稱列＋狀態卡下方的提示（資料太大、建立者久未同步、晚到的全勤、被略過）
            // （取景搭配 -screenshotScroll=familyCode）。1.17.1 第二輪（審查 P3-10）：「過期」已不顯示，改設 D／H 的新提示。
            if args.contains("-screenshotMemberNotices") {
                syncService.twoWaySyncRoute = .member
                syncService.memberUploadState = .submittedWaitingForMerge(at: Date())
                syncService.memberRecordDiagnostic = MemberRecordProblem.tooLargeCode
                syncService.memberCreatorQuiet = MemberCreatorQuiet(days: 9, stars: 5)
                syncService.memberLateBonusEvents = 2
                syncService.memberSkippedStarEvents = 3
                syncService.memberClockAheadBy = 600   // WP-G：時鐘偏快提示（512 KB 堆疊閘門一起走）
                MemberRecordLabel.set(String(localized: "媽媽的 iPhone"), code: familyCode)
            }
            // 1.17 PR7 驗收必修 6：建立者端——成員版本比這台新、容量診斷（取景 -screenshotScroll=familyCode）
            // 與舊版裝置清單（取景 -screenshotScroll=sync）。
            if args.contains("-screenshotCreatorNotices") {
                syncService.twoWaySyncRoute = .creator
                syncService.creatorRoster = FamilyRosterPayload(members: [])
                syncService.creatorMembersNeedingUpgrade = 1
                syncService.creatorStoppedAbsorbing = true
                syncService.creatorRefusedAtCapacity = 4
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    legacyWriters = [
                        LegacyOverwriteStore.Writer(deviceName: "iPad (2018)", lastWrittenAt: Date().addingTimeInterval(-7_200),
                                                    lastDetectedAt: Date()),
                        LegacyOverwriteStore.Writer(deviceName: "3F2504E0-4F89-11D3-9A0C-0305E82C3301",
                                                    lastWrittenAt: Date().addingTimeInterval(-3 * 86_400),
                                                    lastDetectedAt: Date()),
                    ]
                }
            }
            // 1.17 PR7 驗收必修 4：「雙向同步前的備份」列（-screenshotScroll=data）與推頁（=preActivationBackups）。
            if args.contains("-screenshotPreActivationBackups") || args.contains("-screenshotPush=preActivationBackups") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    preActivationBackups = [
                        PreActivationBackupEntry(url: URL(fileURLWithPath: NSTemporaryDirectory())
                                                    .appendingPathComponent("\(familyCode)-20260923-141502.json"),
                                                 savedAt: Date().addingTimeInterval(-3_600), byteCount: 245_760),
                        PreActivationBackupEntry(url: URL(fileURLWithPath: NSTemporaryDirectory())
                                                    .appendingPathComponent("\(familyCode)-20260901-090011.json"),
                                                 savedAt: Date().addingTimeInterval(-22 * 86_400), byteCount: 198_400),
                    ]
                }
                if args.contains("-screenshotPush=preActivationBackups") {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { showPreActivationBackups = true }
                }
            }
            if args.contains("-screenshotScroll=data") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    scrollProxy.scrollTo("settingsData", anchor: .center)
                }
            }
            if args.contains("-screenshotScroll=legacyWriters") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                    scrollProxy.scrollTo("settingsLegacyWriters", anchor: .center)
                }
            }
            // 1.16 旅行共享：撥假狀態（-screenshotTravelShare=…）＋ push 詳情頁。
            TravelShareScreenshotHook.applyIfRequested()
            if args.contains("-screenshotPush=travelShare") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    showTravelShareDetail = true
                }
            }
            if args.contains("-screenshotPush=travelShareIntro") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    activeSheet = .travelShareIntro(photoCount: 12, megabytes: 6)
                }
            }
            // 1.16 家庭刪除修正：驗證「刪除整個家庭」確認頁與「離開／只清這台」確認 alert
            //（simctl 可截圖但不能點）。alert 用 "=leaveSame"／"=leaveUnknown"／"=leaveOther"／
            // "=clearCreator" 選文案版本。
            if args.contains("-screenshotPush=deleteWholeFamily") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    activeSheet = .deleteWholeFamily
                }
            }
            // WP1：加入其他家庭前要先離開／建立新的家庭代碼確認／輸入原本的家庭代碼。
            if args.contains("-screenshotPush=leaveFirst") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { showLeaveFirstAlert = true }
            }
            if args.contains("-screenshotPush=newFamilyCode") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { showNewCodeConfirm = true }
            }
            if args.contains("-screenshotPush=rejoin") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { showJoinAlert = true }
            }
            // 第四輪審查：打開 iCloud 同步前的確認、撤回時家庭已被刪的「保留／刪除」提示。
            if args.contains("-screenshotPush=enableICloudConfirm") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { showEnableICloudConfirm = true }
            }
            if args.contains("-screenshotPush=cancelAlreadyDeleted") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    wholeFamilyDeletionInfo = WholeFamilyDeletionInfo(
                        message: WholeFamilyDeletionCancelResult.alreadyDeleted.message, offersKeepOrDeleteLocal: true
                    )
                }
            }
            let clearPlans: [String: DeviceClearPlan] = [
                "-screenshotPush=leaveSame": .init(action: .leaveAndClearThisDevice, relation: .sameAsCreator),
                "-screenshotPush=leaveUnknown": .init(action: .leaveAndClearThisDevice, relation: .unknown),
                "-screenshotPush=leaveOther": .init(action: .leaveAndClearThisDevice, relation: .differentFromCreator),
                "-screenshotPush=clearCreator": .init(action: .clearThisDevice, relation: .sameAsCreator),
            ]
            if let plan = clearPlans.first(where: { args.contains($0.key) })?.value {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    deviceClearPlan = plan
                }
            }
            // 刪除整個家庭沒做完時的四種 alert（只顯示；按鈕要有進行中紀錄才會動作）。
            let failures: [String: WholeFamilyDeletionFailure] = [
                "-screenshotPush=deleteUnchanged": .cloudUnchanged,
                "-screenshotPush=deleteUncertain": .cloudUncertain,
                "-screenshotPush=deleteAlreadyDeleted": .familyAlreadyDeleted,
                "-screenshotPush=deleteInterrupted": .interrupted,
            ]
            if let failure = failures.first(where: { args.contains($0.key) })?.value {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    wholeFamilyDeletionFailure = failure
                }
            }
        }
        #endif
        .sheet(item: $activeSheet) { sheet in
            // 1.17.0 (2)：sheet 內容的 switch 拆成 struct（同樣是堆疊用量考量）。
            SettingsSheetContent(
                sheet: sheet,
                family: family,
                familyCode: familyCode,
                isVerifiedCreator: effectiveRole == .creator,
                twoWaySyncActive: syncService.twoWaySyncRoute == .creator,
                activeSheet: $activeSheet,
                onSaved: syncAfterEdit,
                onContinueDeletion: { continueDeletion(after: $0) },
                onDeleteAllData: deleteAllData
            )
        }
        .sheet(isPresented: $showSyncLabPIN) {
            // §7.3（PR7 §4）：環境與允許名單都過了才會走到這裡；進選單前最後一道是家長 PIN。
            if let family {
                ParentPINGateSheet(
                    family: family,
                    subtitle: String(localized: "開發者選項需要家長同意，請輸入家長 PIN。")
                ) {
                    // 讓 PIN sheet 的收合動畫先跑完，SwiftUI 才不會吃掉下一個 presentation。
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        showSyncLab = true
                    }
                }
            }
        }
        .sheet(isPresented: $showSyncLab) {
            SyncLabView()
        }
        .sheet(isPresented: $showClearOverridePIN) {
            // 實測前必修第二輪（建議二）：覆寫讀不到環境或 Apple ID、同步實驗室也打不開時，同步卡上的出口。
            if let family {
                ParentPINGateSheet(
                    family: family,
                    subtitle: String(localized: "清除開關覆寫需要家長同意，請輸入家長 PIN。")
                ) {
                    syncService.clearDebugOverride()
                    syncService.sync(family: family, profiles: family.profiles ?? allProfiles, context: modelContext)
                }
            }
        }
        }
    }

    /// Hoisted out of `body` — the inline closure pushed the modifier chain
    /// past what the type-checker handles in reasonable time (same reason
    /// the alert bindings above are hoisted).
    private func handleOnAppear() {
        #if DEBUG
        // 1.17.0 (1) 真機堆疊溢位的量測（-typeMetrics）：listWithSheet／listWithFilePorts 的具體
        // 型別名稱長度與巢狀深度，寫到 tmp/typeMetrics/SettingsView.txt（stack117 的腳本讀）。
        // 量測本身會把整條 view 值攤在堆疊上，所以離開渲染堆疊、下一輪 run loop 再做。
        if ViewTypeMetrics.isRequested {
            DispatchQueue.main.async {
                ViewTypeMetrics.record("SettingsView", [
                    ViewTypeMetrics.measure("listWithSheet", listWithSheet),
                    ViewTypeMetrics.measure("listWithFilePorts", listWithFilePorts),
                ])
            }
        }
        #endif
        checkNotificationStatus()
        legacyCleanupError = UserDefaults.standard.string(forKey: LegacyTravelMigration.cleanupErrorKey)
        // WP1 item 4：**不再自動產生家庭代碼**。同 Apple ID 的新裝置（或重裝 App）經鏡射拿到
        // 家庭、本機沒有代碼時，以前會悄悄換一個新代碼上傳，家庭就分成兩個（審查 snapshot A4／
        // destructive A6）。代碼空白時家庭代碼卡改成「家庭代碼遺失」，由使用者選「輸入原本的
        // 家庭代碼」或「建立新的家庭代碼」；沒有代碼期間不同步。
        // 1.16：刪除整個家庭進行中（代碼已先清掉、記在進行中紀錄裡）→ 提示繼續刪除或撤回。
        let pendingDeletion = WholeFamilyDeletionJournal.pending()
        if pendingDeletion != nil, !isDeletingAll, wholeFamilyDeletionFailure == nil {
            wholeFamilyDeletionFailure = .interrupted
        }
        // Screenshot mode: skip CloudKit network calls so the UI never
        // shows sync errors ("CREATE operation not permitted" etc.) in
        // App Store marketing screenshots taken on the simulator.
        let isScreenshotMode = ProcessInfo.processInfo.arguments.contains("-screenshotMode")
        if isScreenshotMode {
            syncService.syncError = nil
            return
        }
        Task {
            iCloudAvailable = await CloudKitSharingService.shared.checkAccountStatus()
        }
        resolveFamilyRoleIfNeeded()
        // Full sync pass (fetch → merge → push). The 1.7 build did an
        // unconditional upload here, which could clobber the cloud
        // with stale local state; read-merge-write can't.
        if let fam = family {
            syncService.sync(family: fam, profiles: allProfiles, context: modelContext)
        }
    }

    private var sortedLevels: [LevelDefinition] {
        (family?.levelDefinitions ?? []).sorted { $0.order < $1.order }
    }

    // MARK: - Parent / Sharing Section

    /// 「家長帳號共享」區的 footer。
    /// * 1.16 路線（開關關閉，`twoWaySyncRoute == nil`）：一字不動——用代碼加入的家長（不同 Apple ID）
    ///   寫不回公開庫，不承諾「任何變更都會自動推送」。
    /// * 雙向同步開啟時（PR7 驗收建議 2）：上面那句和同一頁的成員狀態卡（「已送出，等合併」）矛盾，
    ///   改成照實寫——合併後同步給全家、延遲「幾分鐘到幾小時」（鐵則 3，不寫「即時」）。
    static func parentSectionFooter(twoWaySyncActive: Bool) -> String {
        if twoWaySyncActive {
            return String(localized: "將「家庭代碼」傳給另一位家長，對方在 App 中輸入代碼即可加入。雙向同步開啟時，用代碼加入的家長所做的修改，會在建立家庭的那支手機合併後同步給全家，通常需要幾分鐘到幾小時。")
        }
        return String(localized: "將「家庭代碼」傳給另一位家長，對方在 App 中輸入代碼即可加入。建立家庭的裝置所做的變更會自動同步給其他家長；用代碼加入的家長所做的修改，目前只保存在自己的裝置。")
    }

    static func timeText(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    /// 實測前必修第二輪（建議二）：存了開關覆寫、閘門卻判斷不了開關時，同步卡上的說明（講清楚是哪一樣讀不到、
    /// 這台現在的狀態、怎麼恢復）。
    static func debugOverrideStallText(_ stall: DebugOverrideStall) -> String {
        switch stall {
        case .environmentUnavailable:
            return String(localized: "這台設定了同步實驗室的開關覆寫，但讀不到 App 的安裝資訊（TestFlight 或 Xcode），無法判斷開關，這台的家庭同步已暫停。請確認網路正常後重新開啟 App；一直這樣的話，按「清除開關覆寫」恢復一般同步。")
        case .identityUnavailable:
            return String(localized: "這台設定了同步實驗室的開關覆寫，但讀不到這台的 Apple ID，無法判斷開關，這台的家庭同步已暫停。請確認已登入 iCloud、網路正常後重新開啟 App；一直這樣的話，按「清除開關覆寫」恢復一般同步。")
        }
    }

    /// 實測前必修第三輪：［清除開關覆寫］的後果（同一張卡上、按鈕之前）。清除＝跟隨遠端開關：遠端開關是新鮮可信的 0 時，
    /// 建立者裝置下一輪就把家庭記錄寫成關；之後要再「強制開啟」，重開防護要求關閉之後換過世代（規格 §7.3），
    /// 所以得先在 Console 把 generation 加 1。成員裝置清除不會改家庭記錄，句子照實寫「這台是建立家庭的裝置時」。
    static var clearOverrideReopenNote: String {
        String(localized: "清除之後，如果這台是建立家庭的裝置、而遠端開關是關，家庭記錄會被寫成關；之後要再「強制開啟」，必須先在 CloudKit Console 把 appconfig-v1 的 generation 加 1。")
    }

    /// 「成員 2 位」／「成員 2 位・等待允許 1 位」。
    static func familyMembersSubtitle(active: Int, pending: Int) -> String {
        guard pending > 0 else { return String(localized: "成員 \(active) 位") }
        return String(localized: "成員 \(active) 位・等待允許 \(pending) 位")
    }

    /// 1.17 §5.3（B5-5）：檔案存在性查詢改事件驅動（onAppear 與 lastSyncTime 變化時）。
    /// PR7 驗收必修 4／6：同一個時機順便重查 §6 備份檔清單與舊版裝置清單（都不在 body 裡碰檔案）。
    private func refreshRecentDeletionsRow() {
        hasRecentDeletions = !familyCode.isEmpty && syncService.hasRecentDeletionsEntry(code: familyCode)
        preActivationBackups = PreActivationBackupEntry.load()
        legacyWriters = familyCode.isEmpty ? [] : LegacyOverwriteStore.recentWriters(code: familyCode)
    }

    /// PR7 驗收必修 5：設定頁的 §6 入口（「開始檢視」鈕與常駐列）打開**同一個**全螢幕——
    /// ParentTabView 的 cover（`appState.showMemberActivationReview`）。旗標已經是 true 卻沒看到畫面
    /// ＝上一次呈現撞上別的 sheet 沒成功（SwiftUI 不會自己重試）：先收再開，家長不會被卡住。
    private func openActivationReview() {
        guard appState.showMemberActivationReview else {
            appState.showMemberActivationReview = true
            return
        }
        appState.showMemberActivationReview = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            appState.showMemberActivationReview = true
        }
    }

    /// 1.17 PR7（§5.5 緩解 2）：刪小孩確認訊息。1.16 的句子一字不動；成員路線（這台在這個
    /// 代碼上走過成員路線）才**追加**舊版裝置警語——開關關閉時 `MemberSyncState.<code>`
    /// 從來沒被寫過、`memberRoute` 永遠 false，字面與 1.16 完全相同（鐵則 1）。
    static func deleteChildMessage(name: String, memberRoute: Bool) -> String {
        let base = String(localized: "將會刪除「\(name)」的所有任務和記錄；這個小孩的日記（含錄音與照片）也會一併刪除，建議先到「日記備份」匯出。此操作無法復原。")
        guard memberRoute else { return base }
        return base + "\n\n" + String(localized: "家裡如果有還沒更新到 1.16 以上的裝置，那台裝置會立刻永久刪除這個小孩的紀錄，包括日記，無法復原。")
    }

    // MARK: - Notification Section

    /// Children's names baked into the reminder copy (S2.2.5).
    private var reminderChildNames: [String] {
        children.map(\.name)
    }

    // MARK: - Sync Section

    private func retryLegacyTravelCleanup() {
        guard !isRetryingLegacyCleanup else { return }
        isRetryingLegacyCleanup = true
        let container = modelContext.container
        Task {
            _ = await LegacyTravelMigration.retryCleanup(container: container)
            await MainActor.run {
                legacyCleanupError = UserDefaults.standard.string(forKey: LegacyTravelMigration.cleanupErrorKey)
                isRetryingLegacyCleanup = false
            }
        }
    }

    /// 開關切換：打開且還沒看過說明卡 → 先算本機照片張數／大小再彈一次性說明卡
    /// （「開始共享」才真的觸發引擎；「先不要」關回去）；已看過 → 直接通知引擎
    /// （setEnabled(true) 內部已跑一輪，不再多叫 syncNow）。
    private func handleTravelShareToggle(_ enabled: Bool) {
        if enabled, !TravelShareIntro.hasShown {
            presentTravelShareIntro()
            return
        }
        Task { await TravelShareEngine.shared.setEnabled(enabled) }
    }

    /// 背景算本機照片張數／大小 → 彈一次性說明卡。
    private func presentTravelShareIntro() {
        let container = modelContext.container
        Task {
            let stats = await TravelShareIntro.localPhotoStats(container: container)
            activeSheet = .travelShareIntro(
                photoCount: stats.count,
                megabytes: TravelShareUIText.megabytes(fromBytes: stats.bytes)
            )
        }
    }

    /// Saves any pending local changes (wakes up SwiftData's CloudKit exporter)
    /// and then fetches diagnostics so the user can see sync state. There's no
    /// public "push now" API on NSPersistentCloudKitContainer, but saving is
    /// what triggers the background exporter in practice.
    private func runSyncCheck() {
        isCheckingSync = true
        // 1) Flush local context — this enqueues any pending changes for upload.
        do {
            try modelContext.save()
        } catch {
            saveError = error.localizedDescription
        }
        // 1.17 交接項 (1)（SYNC_PR7_DESIGN.md §3.1）：手動同步＝發現查詢一定查（§3.4，
        // 不受 10 分鐘節流）。`requestMemberDiscovery` 嚴守包在 `creatorRoster != nil`
        // 內——開關關閉時它永遠是 nil，一行都不多。
        // PR7 驗收建議 1：順帶跑的那一輪家庭同步**只在雙向路線上**才跑（`twoWaySyncRoute` 開關關閉時
        // 永遠 nil）——1.16 的「立即同步並檢查狀態」只 flush＋抓鏡射診斷，開關關閉時一行不多。
        if syncService.creatorRoster != nil {
            syncService.requestMemberDiscovery(.manualSync)
        }
        if syncService.twoWaySyncRoute != nil, let family = families.primary {
            syncService.sync(family: family, profiles: allProfiles, context: modelContext)
        }
        Task {
            let diag = await CloudKitSharingService.shared.fetchSyncDiagnostics()
            await MainActor.run {
                syncDiagnostics = diag
                iCloudAvailable = diag.isAccountAvailable
                lastSyncCheck = Date()
                isCheckingSync = false
            }
        }
    }

    static func deletionIcon(for action: FamilyDeletionAction) -> String {
        switch action {
        case .deleteWholeFamily: return "trash.fill"
        case .clearThisDevice: return "iphone.slash"
        case .leaveAndClearThisDevice: return "rectangle.portrait.and.arrow.right"
        }
    }

    /// `hasFamilyCode` false（體驗審查 nit）：這台沒有連上任何家庭，「離開家庭」說不通 → 「清除這台裝置的資料」。
    static func deletionTitle(for action: FamilyDeletionAction, role: EffectiveFamilyRole, hasFamilyCode: Bool = true) -> String {
        switch action {
        case .deleteWholeFamily:
            return role == .creator
                ? String(localized: "刪除整個家庭")
                : String(localized: "刪除整個家庭（限建立家庭的裝置）")
        case .clearThisDevice:
            return String(localized: "只清除這台裝置")
        case .leaveAndClearThisDevice:
            return hasFamilyCode
                ? String(localized: "離開家庭並清除這台裝置")
                : String(localized: "清除這台裝置的資料")
        }
    }

    static func deletionSubtitle(for action: FamilyDeletionAction) -> String {
        switch action {
        case .deleteWholeFamily:
            return String(localized: "雲端上的家庭與這台裝置的資料都會清除")
        case .clearThisDevice:
            return String(localized: "家庭會繼續存在，其他裝置照常使用")
        case .leaveAndClearThisDevice:
            return String(localized: "其他家人的裝置與雲端資料都不受影響")
        }
    }

    /// WP1：沒有家庭代碼時只剩清除這台。
    static func deletionFooter(for role: EffectiveFamilyRole, hasFamilyCode: Bool) -> String {
        guard hasFamilyCode else {
            return String(localized: "這台裝置目前沒有連上任何家庭代碼，不會和其他家人同步。清除只會影響這台裝置的資料。")
        }
        return deletionFooter(for: role)
    }

    static func deletionFooter(for role: EffectiveFamilyRole) -> String {
        switch role {
        case .creator:
            return String(localized: "刪除整個家庭：雲端上的家庭資料與這台裝置的資料都會清除，其他家長的裝置會收到通知，由他們決定保留或清除那台裝置上的資料。只清除這台裝置：家庭會繼續存在，其他裝置照常使用。")
        case .member:
            return String(localized: "離開家庭只會清除這台裝置的資料，其他家長與孩子的裝置、以及家庭的雲端資料都不受影響。刪除整個家庭請由建立家庭的裝置操作。")
        case .unknown:
            return String(localized: "這台裝置在更新前就已使用這個家庭，App 無法確認它是不是建立家庭的那台。如果家庭是你在這台建立的，或只有你在使用，請選「刪除整個家庭」，雲端資料才會一起刪除；如果是用其他家長給的家庭代碼加入的，請選「離開家庭並清除這台裝置」。")
        }
    }

    /// 旅行共享卡片的開關說明：清掉雲端照片的方式依角色而不同（UX 審查：舊版寫的
    /// 「刪除所有資料」按鈕已經不在；member 刪不到共享區域）。
    static func travelShareFooter(for role: EffectiveFamilyRole) -> String {
        switch role {
        case .creator:
            return String(localized: "關閉只會停止這台裝置的同步：已下載的照片留在這台裝置，共享區域和另一位家長的照片不受影響；要清掉雲端上的共享照片，請用下方「刪除整個家庭」。")
        case .member, .unknown:
            return String(localized: "關閉只會停止這台裝置的同步：已下載的照片留在這台裝置，共享區域和另一位家長的照片不受影響。共享照片存在建立共享區域那台裝置的 iCloud；離開家庭只會清除這台裝置上的照片。")
        }
    }

    /// WP1 item 6：「加入其他家庭代碼」改成說明要先離開（離開的按鈕名稱依角色）。
    static func leaveFirstMessage(for role: EffectiveFamilyRole) -> String {
        let leaveAction: FamilyDeletionAction = role == .creator ? .clearThisDevice : .leaveAndClearThisDevice
        let leaveTitle = deletionTitle(for: leaveAction, role: role)
        return String(localized: "加入另一個家庭時，對方的資料會和這台裝置上的家庭合併：名字相同的孩子可能被當成同一位，兩個家庭的資料也會混在一起。請先用下方的「\(leaveTitle)」離開目前的家庭，重新開啟 App 後再輸入家庭代碼加入。")
    }

    /// WP1 item 4：「家庭代碼遺失」卡的說明。
    static var familyCodeMissingMessage: String {
        String(localized: "這台裝置上有家庭資料，但找不到家庭代碼（例如重新安裝 App、換了新裝置，或保留資料離開了家庭）。找回代碼之前，這台不會和其他家人同步。")
    }

    /// WP1 item 4：「建立新的家庭代碼」的確認說明。第四輪審查：同一個 Apple ID 的裝置共用同一份
    /// 鏡射資料，不會「兩邊不互相同步」——另一台若還在原本的家庭，同一份資料會同時上傳到新舊兩個代碼。
    static var newFamilyCodeMessage: String {
        String(localized: "這台會用新的家庭代碼，把目前的家庭資料上傳到 iCloud，其他家人要用新代碼重新加入。使用同一個 Apple ID 的其他裝置會繼續共用這份資料；如果那些裝置還在原本的家庭，同一份資料會同時出現在新舊兩個家庭代碼，這種情況建議改用「輸入原本的家庭代碼」。")
    }

    /// 第四輪審查（稽核 mirror A3 fix (3)）：打開「啟用 iCloud 同步」前的確認。主 store 會以 .automatic
    /// 鏡射開起來、匯入這個 Apple ID 私有庫裡的全部資料——清除過的裝置會把原本的家庭帶回來。
    static func enableICloudSyncMessage(offAfterLeaving: Bool) -> String {
        offAfterLeaving
            ? String(localized: "這台在離開家庭或清除資料時關閉了 iCloud 同步。打開後，這個 Apple ID 在 iCloud 上原本的點點任務資料（可能包含之前的家庭）會回到這台，可能出現兩個家庭或重複的孩子；這台現在的家庭也會同步到使用同一個 Apple ID 的其他裝置。和其他家人的家庭同步不需要打開這個開關。需要重新開啟 App 才會生效。")
            : String(localized: "打開後，這台會和使用同一個 Apple ID 的其他裝置同步，並恢復和其他家人的家庭同步。如果這個 Apple ID 在 iCloud 上還有別的家庭資料，也會回到這台，可能出現兩個家庭。需要重新開啟 App 才會生效。")
    }

    /// WP1 item 4／6：「輸入原本的家庭代碼」查到的家庭和這台沒有相同的孩子。
    static var rejoinDifferentFamilyMessage: String {
        String(localized: "這個家庭代碼的家庭和這台裝置上的家庭沒有相同的孩子，看起來不是原本的家庭。為了不把兩個家庭的資料混在一起，無法用這個代碼重新連結；如果要加入另一個家庭，請先離開目前的家庭。")
    }

    static func pinPrompt(for action: FamilyDeletionAction) -> String {
        action == .deleteWholeFamily
            ? String(localized: "刪除整個家庭前，請再次輸入家長 PIN。")
            : String(localized: "清除這台裝置的資料前，請再次輸入家長 PIN。")
    }

    // MARK: - Actions

    /// 1.13 (#6)：家長端編輯小孩／家長／等級、新增小孩後立即推送（1.17 起只有建立者或
    /// 同一個 Apple ID 的裝置寫得回去，用代碼加入的成員只會下載），以前這四條路徑只靠下次進設定頁、其他
    /// mutation 或回前景（60 秒節流）才順便帶上。sync() 本身會合併 in-flight
    /// 的請求並補跑一次，多叫不會重複上傳。
    private func syncAfterEdit() {
        guard let fam = family else { return }
        syncService.sync(family: fam, profiles: allProfiles, context: modelContext)
    }

    private func deleteChild(_ child: UserProfile) {
        // Record the tombstone BEFORE deleting so the other parent's device
        // deletes the child too instead of resurrecting them on next merge.
        //
        // 1.17.1 第二輪（H2）：和兩段式卡片的［刪除］走同一條路（`confirmDelete`：寫標記 → 刪列 → 存檔），
        // 建立者路線上多兩件事——cascade 之前切一份 vault（`canonicalStars`＝這台最近一次發布的值）、
        // 存檔成功後記 journal（decision＝deleted）。vault 內 30 天的小孩算 parked，`extStarsWritten` 續帶他的
        // canonical 星星；成員按［保留］把他寫回來時，建立者合併的 B 就有他的值，不會復活成 0 顆。
        // 開關關閉／成員裝置沒有 `<code>.deletions.json`，兩個掛鉤是零副作用，行為和以前相同。
        do {
            try PendingChildDeletionDecision.confirmDelete(child, family: family, context: modelContext)
        } catch {
            saveError = error.localizedDescription
        }
        if let fam = family {
            syncService.sync(family: fam, profiles: allProfiles, context: modelContext)
        }
    }

    // MARK: - Family deletion flows（1.16 FAMILY_DELETE_1.16_SPEC）

    private func beginDeletion(_ action: FamilyDeletionAction) {
        // member 沒有刪除整個家庭的入口（UI 不會出現；這裡再守一次）。
        guard deletionOptions.actions.contains(action) else { return }
        // 上一次「刪除整個家庭」還沒做完：先處理它（繼續或撤回），不疊新的動作。
        if WholeFamilyDeletionJournal.pending() != nil {
            wholeFamilyDeletionFailure = .interrupted
            return
        }
        if action == .deleteWholeFamily, let reason = wholeFamilyDeletionBlocker {
            wholeFamilyBlockedReason = reason
            return
        }
        activeSheet = .verifyDeletePIN(action)
    }

    /// store 裡混了互不相干的家庭時不能刪整個家庭（會連別的家庭一起刪、經鏡射傳出去）。
    private var wholeFamilyDeletionBlocker: String? {
        let memberIDs = families.map { Set(($0.profiles ?? []).map(\.id)) }
        guard FamilyDeletionPolicy.hasUnrelatedFamilies(memberIDsPerFamily: memberIDs) else { return nil }
        return Self.unrelatedFamiliesBlockedMessage
    }

    static var unrelatedFamiliesBlockedMessage: String {
        String(localized: "這台裝置上有不只一個家庭的資料（可能是 iCloud 從使用同一個 Apple ID 的其他裝置同步進來的）。為了不刪到其他家庭，無法從這台刪除整個家庭；你仍然可以只清除這台裝置的資料。")
    }

    static var notCreatorAppleIDMessage: String {
        String(localized: "這個家庭是由另一個 Apple ID 建立的，這台目前登入的 iCloud 帳號沒有權限刪除整個家庭。你仍然可以只清除這台裝置的資料。")
    }

    /// PIN 驗證通過後：刪除整個家庭 → 輸入代碼確認；只清這台／離開 → 先查 Apple ID
    /// 關係，再顯示對應做法的確認（R3）。
    private func continueDeletion(after action: FamilyDeletionAction) {
        switch action {
        case .deleteWholeFamily:
            activeSheet = .deleteWholeFamily
        case .clearThisDevice, .leaveAndClearThisDevice:
            prepareDeviceClear(action)
        }
    }

    private func prepareDeviceClear(_ action: FamilyDeletionAction) {
        guard !isPreparingDeviceClear, !isDeletingAll else { return }
        isPreparingDeviceClear = true
        let code = familyCode
        let isScreenshotMode = ProcessInfo.processInfo.arguments.contains("-screenshotMode")
        Task { @MainActor in
            // 拿不到（未登入、離線、模擬器）＝unknown → 比照同 Apple ID 走重新開啟清除。
            let relation: AppleIDRelation = isScreenshotMode
                ? .unknown
                : await syncService.creatorRelation(code: code)
            isPreparingDeviceClear = false
            inferredCreatorRelation = relation
            // 1.17.1 第二輪（M13）：清除會一併刪 §6 啟用前的備份，確認頁照實寫。
            deviceClearPlan = DeviceClearPlan(action: action, relation: relation,
                                              deletesPreActivationBackups: !PreActivationBackup.files().isEmpty)
        }
    }

    /// 舊版升上來沒有角色標記：本機痕跡推得出 member 就寫回；雲端 Apple ID 比對的結果
    /// 只放在這次畫面（inferredCreatorRelation），不寫回（R1）。
    private func resolveFamilyRoleIfNeeded() {
        guard FamilyRole(rawValue: familyRoleRaw) == nil else { return }
        let local = FamilyRolePolicy.resolve(
            stored: nil,
            hasPendingJoinPINSetup: UserDefaults.standard.bool(forKey: FamilyRoleStore.needsPINSetupAfterJoinKey),
            creatorRelation: nil
        )
        if let role = local.roleToPersist {
            FamilyRoleStore.set(role)
            return
        }
        let code = familyCode
        // WP1 item 7：使用者親手關掉「啟用 iCloud 同步」時不為了推角色去碰雲端（按刪除時才查）；
        // App 為了清除這台而關的照常（第四輪審查，FamilySyncGate.publicSyncConsented）。
        guard !code.isEmpty, CloudKitSyncService.isICloudSignedIn, FamilySyncGate.publicSyncConsented(),
              !ProcessInfo.processInfo.arguments.contains("-screenshotMode") else { return }
        Task { @MainActor in
            let relation = await syncService.creatorRelation(code: code)
            // 查詢期間換了家庭（加入別的代碼）就不採用。
            guard familyCode == code else { return }
            inferredCreatorRelation = relation
        }
    }

    /// 只清這台／離開（R3）：不論 Apple ID 關係都走重新開啟清除——私有庫鏡射是同一個
    /// Apple ID 的所有裝置共用，這次 process 裡刪任何一列都會傳到那些裝置（不同 Apple ID
    /// 的成員也一樣：傳到的是他自己的其他裝置，例如用同一個 Apple ID 的孩子 iPad）。
    private func performDeviceClear(_ plan: DeviceClearPlan) {
        armDeferredDeviceWipe()
    }

    /// 這次 process **不刪任何一列**，不寫刪除標記、不刪 family-<code>、不刪私有 zone、
    /// 不刪旅行共享 zone（就算這台是旅行 owner，也只清本機 state）。只清不在 store 裡的
    /// 本機狀態，關掉 iCloud 同步並記旗標；ContentView 立刻換成「請重新開啟」畫面，
    /// 下次啟動由容器工廠在建立 ModelContainer 前刪檔（DeviceLocalWipe）。
    private func armDeferredDeviceWipe() {
        guard !isDeletingAll else { return }
        travelShareDeleteError = nil
        // 1.17 §3.5：這台走過成員路線才多做「送出 outbox → 記錄清成 left → 刪記錄」。
        // `MemberSyncState.<code>` 只有成員／建立者路線寫得到——**開關從沒開過時這個判定是 false**，
        // 下面那兩行和 1.16 逐字相同。1.17.2 更正：開過再關時 key 還在（role 仍是 member、`activated`
        // 是 false），照樣走這一段，而且**刻意不比照建立者分支（P3-7）加 activated 判定**：
        // ① 關閉期間成員照 1.16 寫不進 family-<code>、建立者也不讀成員記錄（state-only 發布），outbox
        //    裡沒有結局的事件（不在 A、也沒被決定）確實沒進家庭資料——盤點後要家長確認是對的，筆數和
        //    關閉期間狀態卡「有 N 筆星星變動暫停傳回」是同一份（`readiness` 讀記錄上的 A／已決定）；
        // ② 成員記錄還在公開庫（含 dataJSON），要照 §3.5 清成 left 並刪除（F14），跳過這一段就留下孤兒記錄。
        // 建立者那邊不同：關閉期間它照 1.16 直接上傳星星，outbox 事件的效果已經在上傳的值裡，才不該再問。
        if MemberDeparture.isMemberRoute(code: familyCode), let family = families.primary {
            let code = familyCode
            let profiles = allProfiles
            let context = modelContext
            let confirmed = memberDepartureConfirmed
            Task { @MainActor in
                let departure = syncService.makeDeparture(code: code)
                let readiness = await departure.prepare {
                    _ = await syncService.syncAndWait(family: family, profiles: profiles, context: context)
                }
                if readiness.needsConfirmation && !confirmed {
                    // 1.17.3：開關關閉（狀態卡「雙向同步暫停中」）時要等雙向同步恢復才送得出去，不說「先連上網路再試」。
                    departureWhileTwoWayPaused = syncService.memberPausedStarEvents != nil
                    unsentStarEvents = readiness.unsentStarEvents
                    return
                }
                await departure.retire()
                DeviceLocalWipe.armClearingLocalState()
                appState.logout()
            }
            return
        }
        // 1.17.1 第二輪（H3）：建立者路線也先送一次——上次加星或刪除後離線的話，outbox 與
        // PendingPublishJournal 裡還有沒發布的東西，清掉就永遠送不出去。送完還有剩就列筆數、要家長確認。
        // 1.17.3（審查 P3-7）：進這一段看 `hasCreatorRole`（role＝creator，**不看** activated）；開關從沒開過時沒有
        // 這個 key，走下面和 1.16 逐字相同的兩行。1.17.2 曾改成要 activated，副作用是關閉期間（或重新打開、第一次發布
        // 成功之前）不再盤點 journal：開著時偵測到、還沒發布的刪除紀錄，state-only 發布不會帶，關閉期間沒有任何一條路
        // 送得出去，就這樣跟著清掉。現在 journal 一律盤點；outbox 才看 `isCreatorRoute`（activated）——關閉期間建立者照
        // 1.16 上傳，outbox 事件的效果已經在上傳的星星裡，不該再算成「沒發布」。
        if MemberDeparture.hasCreatorRole(code: familyCode), let family = families.primary {
            let code = familyCode
            let profiles = allProfiles
            let context = modelContext
            let confirmed = memberDepartureConfirmed
            Task { @MainActor in
                _ = await syncService.syncAndWait(family: family, profiles: profiles, context: context)
                // 送完一輪再判一次：這一輪才看到開關關閉（記錄器剛停用、這一輪已照 1.16 上傳）也算「沒有啟用」，不算 outbox。
                let countsOutbox = MemberDeparture.isCreatorRoute(code: code)
                let readiness = MemberDeparture.creatorReadiness(code: code, countsOutbox: countsOutbox)
                if readiness.needsConfirmation && !confirmed {
                    // 1.17.3：雙向沒有在這台啟用、這一輪也沒走建立者路線＝開關關閉：journal 要等雙向同步恢復才發布得出去。
                    // （重新打開、第一次發布還沒成功時路線是建立者，照舊請家長先連上網路再試。）
                    departureWhileTwoWayPaused = !countsOutbox && syncService.twoWaySyncRoute != .creator
                    creatorUnpublished = readiness
                    return
                }
                DeviceLocalWipe.armClearingLocalState()
                appState.logout()
            }
            return
        }
        // 通知、PIN 冷卻、快取、旅行引擎 state（不刪任何 zone，spec §R3 限制）＋ arm；
        // 和「這個家庭已被刪除」頁的清除同一條路。
        DeviceLocalWipe.armClearingLocalState()
        appState.logout()
    }

    /// 刪除整個家庭（R7）：只有 creator／unknown（輸入代碼確認後）會走到這裡。
    private func deleteAllData() {
        // Re-entrancy guard — destructive alerts can re-fire if taps
        // register twice while the alert dismisses.
        guard !isDeletingAll, WholeFamilyDeletionJournal.pending() == nil else { return }
        // member 沒有這個動作（R1）；UI 不會出現，這裡再守一次。
        guard let issuer = FamilyDeletionPolicy.markerIssuer(for: effectiveRole) else { return }
        if let reason = wholeFamilyDeletionBlocker {
            wholeFamilyBlockedReason = reason
            return
        }

        // 進行中紀錄先落盤（代碼＋發出者），再清家庭代碼：App 在途中被殺，下次開設定頁
        // 還接得回去（繼續刪除或撤回），不會讓公開記錄變成孤兒。
        WholeFamilyDeletionJournal(code: familyCode, issuer: issuer).save()

        // Eagerly clear the family code FIRST so any concurrent sync()
        // from onAppear / scene-active observers short-circuits and cannot
        // upload a fresh snapshot while we're tearing down. This closes
        // the race window that would otherwise resurrect the family. 旅行
        // 引擎也比對代碼，會在下一個寫入點停手。
        familyCode = ""
        UserDefaults.standard.removeObject(forKey: "familyCode")

        runCloudDeletionThenLocal()
    }

    /// Cloud phase of delete-whole-family (S2.1.3 → 1.16 R4／R7):
    ///   1. 標記 v2 → 刪資料記錄（先驗權限；失敗就回滾標記，見 markRemoteAsDeleted）；
    ///   2. **只有第 1 步成功**才刪私有 zone（照片／PIN 雜湊等鏡射資料）與旅行 owner zone；
    ///   3. 全部成功才刪本機並清掉進行中紀錄。
    /// 任何一步失敗都停下、保留進行中紀錄（代碼維持清空、同步不會復活家庭），依雲端狀態
    /// 給選項（WholeFamilyDeletionFailure）——不再像 1.13 那樣公開庫刪除失敗仍去刪私有
    /// zone（同 Apple ID 時那個 zone 是別台裝置也在用的）。
    private func runCloudDeletionThenLocal() {
        guard !isDeletingAll, let journal = WholeFamilyDeletionJournal.pending() else { return }
        isDeletingAll = true
        Task { @MainActor in
            let outcome = await runWholeFamilyCloudPhase(journal)
            isDeletingAll = false
            switch outcome {
            case .completed:
                deleteLocalData()
            case .notPermitted:
                // 雲端什麼都沒留下：撤回進行中紀錄、還原代碼。只在這次畫面當成 member
                // （不寫回：Apple ID 會變）。
                WholeFamilyDeletionJournal.clear()
                restoreFamilyCode(journal.code)
                inferredCreatorRelation = .differentFromCreator
                wholeFamilyBlockedReason = Self.notCreatorAppleIDMessage
            case .failed(let failure):
                wholeFamilyDeletionFailure = failure
            }
        }
    }

    private enum WholeFamilyCloudOutcome {
        case completed
        case notPermitted
        case failed(WholeFamilyDeletionFailure)
    }

    private func runWholeFamilyCloudPhase(_ journal: WholeFamilyDeletionJournal) async -> WholeFamilyCloudOutcome {
        travelShareDeleteError = nil
        if !journal.code.isEmpty {
            switch await syncService.markRemoteAsDeleted(code: journal.code, issuer: journal.issuer) {
            case .deleted:
                break
            case .notPermitted:
                return .notPermitted
            case .failed(let cloudUncertain):
                return .failed(cloudUncertain ? .cloudUncertain : .cloudUnchanged)
            }
        }
        // 公開庫的家庭已刪（或從沒上傳過）：後面的失敗只剩「沒清完」。
        let laterFailure: WholeFamilyDeletionFailure = journal.code.isEmpty ? .cloudUnchanged : .familyAlreadyDeleted
        // zoneNotFound counts as success inside.
        guard await syncService.wipePrivateZone() else { return .failed(laterFailure) }
        // 1.16 旅行共享：owner 刪整個共享 zone（zoneNotFound 視為成功；participant 內部
        // 只清 state）。失敗比照私有 zone——停下並提示，不然照片會留在另一位家長看得到
        // 的共享區域裡。familyCode 已在 deleteAllData 清掉，所以用進行中紀錄的代碼（引擎
        // 用它載 state；失敗時 state 檔保留給「重試」）。
        do {
            try await TravelShareEngine.shared.wipeSharedZoneIfOwner(familyCode: journal.code)
        } catch let error as TravelShareError {
            travelShareDeleteError = error.localizedTitle
            return .failed(laterFailure)
        } catch {
            travelShareDeleteError = error.localizedDescription
            return .failed(laterFailure)
        }
        return .completed
    }

    static func buttonRole(for option: WholeFamilyDeletionFailure.Option, in failure: WholeFamilyDeletionFailure) -> ButtonRole? {
        switch option {
        case .retry: return nil
        case .clearThisDeviceOnly, .deleteLocalNow: return .destructive
        case .cancelDeletion: return failure.cancelNeedsCloudCheck ? nil : .cancel
        case .later: return .cancel
        }
    }

    private func handleWholeFamilyDeletionOption(_ option: WholeFamilyDeletionFailure.Option, failure: WholeFamilyDeletionFailure) {
        guard let journal = WholeFamilyDeletionJournal.pending() else { return }
        switch option {
        case .retry:
            runCloudDeletionThenLocal()
        case .later:
            break
        case .cancelDeletion:
            if failure.cancelNeedsCloudCheck {
                verifyAndCancelWholeFamilyDeletion(journal)
            } else {
                finishCancelledWholeFamilyDeletion(journal)
            }
        case .clearThisDeviceOnly:
            // 雲端家庭沒有任何變動：和「只清除這台裝置」同一條路（重新開啟後刪檔，
            // 不經鏡射傳到同 Apple ID 的其他裝置）。家庭照常存在。
            WholeFamilyDeletionJournal.clear()
            armDeferredDeviceWipe()
        case .deleteLocalNow:
            finishLocalDeletionAfterCloudDeletion()
        }
    }

    /// 雲端狀態不確定時的撤回：先查資料記錄與標記（cancelWholeFamilyDeletion）。
    private func verifyAndCancelWholeFamilyDeletion(_ journal: WholeFamilyDeletionJournal) {
        guard !isDeletingAll else { return }
        isDeletingAll = true
        Task { @MainActor in
            let result = await syncService.cancelWholeFamilyDeletion(code: journal.code)
            isDeletingAll = false
            switch result {
            case .restored:
                finishCancelledWholeFamilyDeletion(journal)
            case .alreadyDeleted:
                // 第四輪審查：不自動刪本機（以前按「好」就刪、經鏡射傳出去），由使用者選保留或刪除。
                wholeFamilyDeletionInfo = WholeFamilyDeletionInfo(message: result.message, offersKeepOrDeleteLocal: true)
            case .deletedByOther:
                // 第四輪審查：標記不是這台（釘住的建立者）寫的——別的裝置刪的，不是這次的刪除。
                // 還原代碼、撤回進行中紀錄，用這台的資料重建家庭（WP1 item 3 的建立者修復）。
                repairAfterCancelledWholeFamilyDeletion(journal, message: result.message)
            case .failed:
                wholeFamilyDeletionInfo = WholeFamilyDeletionInfo(message: result.message, offersKeepOrDeleteLocal: false)
            }
        }
    }

    private func finishCancelledWholeFamilyDeletion(_ journal: WholeFamilyDeletionJournal) {
        WholeFamilyDeletionJournal.clear()
        restoreFamilyCode(journal.code)
        wholeFamilyDeletionInfo = WholeFamilyDeletionInfo(
            message: WholeFamilyDeletionCancelResult.restored.message, offersKeepOrDeleteLocal: false
        )
        if let fam = family {
            syncService.sync(family: fam, profiles: allProfiles, context: modelContext)
        }
    }

    /// 撤回時發現家庭是被別的裝置刪的（`.deletedByOther`）：還原代碼、撤回進行中紀錄，再用這台的資料
    /// 重建家庭並刪掉那筆標記（`repairForeignDeletion`；只有釘住的建立者 Apple ID 做得了，否則什麼都不做）。
    /// 修復失敗（離線）也不清任何資料：代碼已還原，回前景時 ContentView 會再試。
    private func repairAfterCancelledWholeFamilyDeletion(_ journal: WholeFamilyDeletionJournal, message: String) {
        WholeFamilyDeletionJournal.clear()
        restoreFamilyCode(journal.code)
        wholeFamilyDeletionInfo = WholeFamilyDeletionInfo(message: message, offersKeepOrDeleteLocal: false)
        guard let fam = family else { return }
        let profiles = allProfiles
        Task { @MainActor in
            let repair = await syncService.repairForeignDeletion(
                code: journal.code, family: fam, profiles: profiles, context: modelContext
            )
            if case .removed = repair, familyCode == journal.code {
                syncService.sync(family: fam, profiles: allProfiles, context: modelContext)
            }
        }
    }

    /// 第四輪審查：撤回時家庭已從雲端刪除，使用者選「保留這台的資料」——離開這個家庭（清代碼、角色、
    /// 進行中紀錄），本機資料全部留著、不經 modelContext 刪任何一列；之後設定頁顯示「家庭代碼遺失」卡。
    /// 家庭既然已從雲端刪除，這台若是旅行共享的建立者，共享區域照原本的刪除流程收掉（失敗排進待清單），
    /// 其他家長不再看得到；這台 Travel.store 裡的旅行不受影響。
    private func keepLocalDataAfterCloudDeletion() {
        guard !isDeletingAll, let journal = WholeFamilyDeletionJournal.pending() else { return }
        isDeletingAll = true
        Task { @MainActor in
            do {
                try await TravelShareEngine.shared.wipeSharedZoneIfOwner(familyCode: journal.code, deferOnFailure: true)
            } catch {
                print("[FamilyDelete] travel share zone wipe deferred: \(error)")
            }
            isDeletingAll = false
            FamilyDetach.keepDataAndLeave()
            inferredCreatorRelation = nil
            travelShareDeleteError = nil
            TravelShareIntro.hasShown = false
            Task { await TravelShareEngine.shared.resetState() }
        }
    }

    /// 家庭已從雲端刪除（其他裝置會各自清除）：本機照常刪（經鏡射傳到同 Apple ID 的
    /// 其他裝置也正確）。沒刪完的旅行 owner zone 排進待清單，回前景自動重試。
    private func finishLocalDeletionAfterCloudDeletion() {
        guard !isDeletingAll, let journal = WholeFamilyDeletionJournal.pending() else { return }
        isDeletingAll = true
        Task { @MainActor in
            do {
                try await TravelShareEngine.shared.wipeSharedZoneIfOwner(familyCode: journal.code, deferOnFailure: true)
            } catch {
                print("[FamilyDelete] travel share zone wipe deferred: \(error)")
            }
            isDeletingAll = false
            deleteLocalData()
        }
    }

    private func restoreFamilyCode(_ code: String) {
        guard !code.isEmpty else { return }
        familyCode = code
        UserDefaults.standard.set(code, forKey: "familyCode")
    }

    /// Local phase of delete-whole-family — only after the family is gone from
    /// the public DB (cloud phase succeeded, or 仍要刪除本機 once the public
    /// record is already deleted). This runs through modelContext, so the
    /// mirror exports the deletions to every device on this Apple ID — correct
    /// here, the whole family is deleted. Returns false when the save failed
    /// (the saveError alert is showing; the in-progress journal stays so the
    /// next visit can retry).
    @discardableResult
    private func deleteLocalData() -> Bool {
        familyCode = ""
        UserDefaults.standard.removeObject(forKey: "familyCode")
        for family in families { modelContext.delete(family) }
        for profile in allProfiles { modelContext.delete(profile) }
        do {
            // 1.16 PR1：旅行住獨立的 Travel store，刪家庭不會 cascade 到旅行——
            // 明確整批刪除（旅行→地點→照片），盡量與家庭刪除同一次 save（跨
            // store 不保證原子，見 TravelStore.deleteAllTravelData；1.15 升級裝置
            // 在主 store 殘留的舊旅行列已由首次啟動的 LegacyTravelMigration 清掉）。
            try TravelStore.deleteAllTravelData(in: modelContext)
            try modelContext.save()
        } catch {
            saveError = error.localizedDescription
            return false
        }

        NotificationService.cancelAllNotifications()
        // Also clear PIN-lockout state so a fresh install on the same
        // device isn't stuck behind the previous install's attempts.
        // （1.13：key 統一由 PINLockoutPolicy 管理，含 1.12.2 新增的
        // pinLastAttemptEpoch。）
        PINLockoutPolicy.clearPersistedState()
        // 1.17 §3.6：這台在這個代碼上的同步狀態（outbox、<code>.creator.json、MemberSyncState）
        // 住在 Application Support/SyncOutbox，上面刪的幾列碰不到；代碼在 deleteAllData 就已經
        // 清掉了，從進行中紀錄拿（它在下一行才被清）。
        if let code = WholeFamilyDeletionJournal.pending()?.code, !code.isEmpty {
            MemberDeparture.clearLocalSyncState(code: code)
        }
        WholeFamilyDeletionJournal.clear()
        // 1.16 家庭刪除修正：角色跟著家庭走；加入後待設 PIN 的旗標也作廢。
        FamilyRoleStore.clear()
        UserDefaults.standard.removeObject(forKey: FamilyRoleStore.needsPINSetupAfterJoinKey)
        // 1.15：Caches 裡的日記／旅行照片縮圖與去過地點的地圖快照一併清掉（隱私）。
        TravelLocalCaches.removeAll()
        // 1.16 旅行共享：本機 engine state 作廢、說明卡重置（下一個家庭再看一次）。
        travelShareDeleteError = nil
        TravelShareIntro.hasShown = false
        Task { await TravelShareEngine.shared.resetState() }

        appState.logout()
        return true
    }

    /// 家庭資料 JSON——設定頁「匯出家庭資料」與「這個家庭已被刪除」頁（WP1）共用。
    /// 第四輪審查（資料安全 nit）：這是備份，另一台刪除、還在等這台決定的小孩也要帶走
    /// （`hiddenChildIds: []`）；只有上傳到家庭的快照才排除他們（PendingChildDeletions）。
    static func familyExportData(family: Family, profiles: [UserProfile]) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try? encoder.encode(FamilySnapshotData(from: family, profiles: profiles, hiddenChildIds: []))
    }

    /// 讀 `familyExportData` 寫出的檔案（「匯入家庭資料」與 1.17.1「雙向同步前的備份 → 還原星星」共用）。
    nonisolated static func familyImportDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private func exportFamilyData() {
        guard let family = families.primary,
              let data = Self.familyExportData(family: family, profiles: allProfiles) else { return }
        exportData = data
        showExporter = true
    }

    /// WP1 item 4：「家庭代碼遺失」卡的「建立新的家庭代碼」（確認後才做，不再自動）。
    private func createNewFamilyCode() {
        guard familyCode.isEmpty, !isDeletingAll, WholeFamilyDeletionJournal.pending() == nil else { return }
        // 舊家庭的旅行共享 claim 指向別的共享區域：清掉，讓新代碼重新選 owner。
        for fam in families {
            fam.travelShareURL = nil
            fam.travelShareUpdatedAt = nil
            fam.travelShareGeneration = nil
            fam.travelOwnerRecordName = nil
        }
        do {
            try modelContext.save()
        } catch {
            saveError = error.localizedDescription
            return
        }
        familyCode = syncService.generateFamilyCode()
        // 這台建立了新的雲端家庭 → creator；建立者的 Apple ID 在第一次上傳成功時釘住。
        FamilyRoleStore.set(.creator)
        inferredCreatorRelation = nil
        FamilyDeletedNotice.clear()
        TravelShareIntro.hasShown = false
        Task { await TravelShareEngine.shared.resetState() }
        if let fam = family {
            syncService.sync(family: fam, profiles: allProfiles, context: modelContext)
        }
    }

    private func importFamilyData(from url: URL) {
        guard url.startAccessingSecurityScopedResource() else {
            importError = String(localized: "無法存取檔案，請重試。")
            return
        }
        defer { url.stopAccessingSecurityScopedResource() }
        do {
            let data = try Data(contentsOf: url)
            // 1.13 (#7)：與雲端同步／加入代碼相同的版本閘門。較新版本的匯出檔
            // 用 synthesized Codable 解會「成功」但靜默丟掉我們不認識的欄位，
            // 再以 v4 格式合併回去——所以先探版本，太新就請使用者更新 App。
            if SnapshotVersionProbe.isFromNewerApp(data) {
                importError = String(localized: "這個匯出檔由較新版本的點點任務建立，請先更新 App 再匯入。")
                return
            }
            let snapshot = try Self.familyImportDecoder().decode(FamilySnapshotData.self, from: data)
            pendingImportSnapshot = snapshot
            // File import is not a join — make sure a stale join code from an
            // earlier aborted join can't leak into this confirmation.
            pendingJoinCode = nil
            importError = nil
            showImportConfirm = true
        } catch {
            importError = String(localized: "無法解析匯入檔案，請確認格式正確。")
        }
    }

    private func applyImport(_ snapshot: FamilySnapshotData) {
        guard let currentFamily = families.primary else { return }
        do {
            // Both paths (join by code, file import) go through the same
            // merge engine — nothing is wholesale-deleted, newer edits win,
            // and no logout is needed: @Query views refresh in place.
            // 1.16 決策 (b)：檔案匯入（不是加入代碼）在 merge 前把四個 travelShare
            // 欄位剝成 nil——匯出檔不視為家庭代碼等級的信任，不能讓本機引擎去
            // accept 別家的 CKShare 或被較高的 generation 搶走 owner。
            let incoming = pendingJoinCode == nil ? snapshot.strippingTravelShare() : snapshot
            // 1.17 交接項 (2)（SYNC_PR7_DESIGN.md §3.2）：匯入的星星差異記成 `import:` 事件，
            // 下一輪同步前先加星也不會讓 V 從 0 起算蓋掉匯入值。recorder 未啟用
            // （開關關閉／1.16 家庭）時 `record` 第一行就 return，一個位元都不寫。
            // 前後都讀 `currentFamily.profiles`（同一個 context 的關聯，merge 完即時可讀）
            // ——不用 @Query 的 `allProfiles`：同一個呼叫內它還是 merge 前的快照。
            let starsBeforeImport = FamilyImportStarDelta.stars(of: currentFamily.profiles ?? [])
            try SnapshotMergeService.mergeRemote(incoming, into: currentFamily, context: modelContext)
            // merge 內部已存檔成功（失敗會 rollback＋rethrow，進不了這一行）。
            FamilyImportStarDelta.recordAfterImport(before: starsBeforeImport,
                                                    after: FamilyImportStarDelta.stars(of: currentFamily.profiles ?? []),
                                                    profiles: currentFamily.profiles ?? [])
            if let code = pendingJoinCode {
                // WP3（稽核 travel A4）：旅行共享的 claim 以這個家庭的雲端快照為準，不和本機的
                // claim 仲裁——本機若留著別的家庭（較早建立）的 claim，它會贏、被上傳到這個家庭的
                // 公開記錄，這個家庭的 owner 下一輪就刪掉自己的共享區域、改加入別家的共享。
                currentFamily.travelShareURL = snapshot.travelShareURL
                currentFamily.travelShareUpdatedAt = snapshot.travelShareUpdatedAt
                currentFamily.travelShareGeneration = snapshot.travelShareGeneration
                currentFamily.travelOwnerRecordName = snapshot.travelOwnerRecordName
                try modelContext.save()
                // Join path: only now — after the user confirmed and the
                // merge applied successfully — commit to the new family code.
                familyCode = code
                pendingJoinCode = nil
                // WP1 item 4／6：設定頁的加入只剩「家庭代碼遺失」卡的「輸入原本的家庭代碼」——
                // 回到原本的家庭，不是加入別人的家庭。這台的家庭資料來自同一個 Apple ID 的鏡射，
                // 分不出是不是建立家庭的那台 → 角色清成 unknown（刪除整個家庭仍要通過釘住建立者的
                // Apple ID 預檢；不同 Apple ID 在設定頁推定為 member）。
                FamilyRoleStore.clear()
                inferredCreatorRelation = nil
                FamilyDeletedNotice.clear()
                // 1.16 旅行共享：換家庭代碼 → 本機 engine state 作廢；說明卡（N 張／約 X MB）
                // 再看一次。WP3：重新加入這個代碼 → 待清單裡同代碼的舊項目作廢（否則回前景的
                // 重試會把重新加入後正在用的共享區域刪掉，稽核 travel A2／mirror A5）。
                TravelShareSettings.removePendingZoneWipe(familyCode: code)
                TravelShareIntro.hasShown = false
                Task { await TravelShareEngine.shared.resetState() }
                // S2.1.1: snapshots don't carry the parent PIN anymore, so a
                // join must not leave this device on the well-known default.
                // Delay past the confirm-alert dismissal animation, same
                // trick as the delete flow.
                if currentFamily.isUsingDefaultPIN {
                    // B5: same persistent flag as the onboarding join path —
                    // killing the app before (or while) the forced sheet is
                    // up must not skip PIN setup; ProfilePickerView and
                    // ParentTabView both re-present on next arrival while
                    // the flag stands and the PIN is still the default.
                    UserDefaults.standard.set(true, forKey: "needsPINSetupAfterJoin")
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        activeSheet = .forcedSetPIN
                    }
                }
            }
            // Push the merged result up (fetch → merge → conditional save).
            // Safe even right after a join: the upload is built from the
            // merged store, so it carries the other family's children rather
            // than clobbering them (the 1.7 poisoned-upload bug class).
            syncService.sync(family: currentFamily, profiles: allProfiles, context: modelContext)
        } catch {
            saveError = error.localizedDescription
            pendingJoinCode = nil
        }
    }

    private func performJoin() {
        let code = joinCode.uppercased().trimmingCharacters(in: .whitespaces)
        guard !code.isEmpty else { return }
        joinCode = ""
        // WP1 item 6：本機已連上一個家庭時不能加入別的家庭（要先離開）。
        guard familyCode.isEmpty else {
            showLeaveFirstAlert = true
            return
        }
        // 6-char legacy codes and 10-char (1.8+) codes are both valid.
        guard CloudKitSyncService.familyCodeAcceptedLengths.contains(code.count) else {
            joinErrorAlert = String(localized: "家庭代碼長度不正確（應為 6–12 碼），請再確認。")
            return
        }
        // 1.12.1：與 Onboarding 同一個守門——未登入 iCloud 碰 CloudKit
        // 會在 CKContainer init 直接閃退。
        guard CloudKitSyncService.isICloudSignedIn else {
            joinErrorAlert = String(localized: "這台裝置還沒登入 iCloud。請先到「設定」App 登入 iCloud，再回來加入家庭")
            return
        }
        // 1.16：上一次「刪除整個家庭」還沒做完——先處理它。加入新家庭後再繼續刪除，
        // 會連新家庭一起刪（私有 zone 與本機所有 Family）。
        if WholeFamilyDeletionJournal.pending() != nil {
            wholeFamilyDeletionFailure = .interrupted
            return
        }
        Task {
            do {
                let snapshot = try await CloudKitSyncService.shared.fetchSnapshot(code: code)
                // WP1（審查 snapshot A11）：只能重新連結**同一個**家庭——兩邊都有孩子時至少要有
                // 一位相同（id）。不相干的家庭合併會把同名的孩子併成一位、兩家資料混在一起。
                let localChildIDs = Set(allProfiles.filter { $0.role == .child }.map(\.id))
                let remoteChildIDs = Set(snapshot.children.compactMap(\.id))
                guard FamilyRejoinPolicy.looksLikeSameFamily(localChildIDs: localChildIDs, remoteChildIDs: remoteChildIDs) else {
                    joinErrorAlert = Self.rejoinDifferentFamilyMessage
                    return
                }
                // Don't persist the code yet — see `pendingJoinCode`.
                pendingJoinCode = code
                pendingImportSnapshot = snapshot
                showImportConfirm = true
            } catch {
                // 1.16（R6）：與 OnboardingView.searchFamily 同一份分類與文案——家庭已被
                // 建立者刪除、真的查不到、連線失敗各自說清楚。
                joinErrorAlert = FamilyJoinFailure(error).message
            }
        }
    }

    /// Settings action for B2: bring back deleted built-in templates/rewards.
    private func restoreDefaultItems() {
        guard let family else { return }
        let result = DataSeeder.restoreDefaultTemplatesAndRewards(for: family, in: modelContext)
        do {
            try modelContext.save()
        } catch {
            saveError = error.localizedDescription
            return
        }
        syncService.sync(family: family, profiles: allProfiles, context: modelContext)
        if result.templates == 0 && result.rewards == 0 {
            restoreResultMessage = String(localized: "內建項目都在，沒有需要恢復的項目。")
        } else {
            restoreResultMessage = String(localized: "已恢復 \(result.templates) 項範本、\(result.rewards) 項獎勵。")
        }
    }

    private func checkNotificationStatus() {
        Task {
            let requests = await UNUserNotificationCenter.current().pendingNotificationRequests()
            let pendingHasReminder = requests.contains { $0.identifier == NotificationService.dailyReminderId }
            // 1.13 (#10)：以使用者的偏好（dailyReminderEnabled）為主。抑制後的
            // 「明天單次」被消耗、或還沒拿到通知授權時，pending 會暫時是空的——
            // 那不代表使用者關掉了提醒；restore 路徑會在下次回前景補排。
            let preferenceEnabled = UserDefaults.standard.bool(forKey: NotificationService.reminderEnabledKey)
            await MainActor.run {
                // 程式性回寫：直接改 @State，不經 notificationsToggleBinding，
                // 所以不會重排／取消任何通知。
                notificationsEnabled = preferenceEnabled || pendingHasReminder
            }
        }
    }
}

// MARK: - Settings card-row treatment

extension View {
    /// Standard Settings row: inner paddings + doodle card + list-row
    /// treatment, so every section row floats consistently on the paper.
    /// Classic (1.8 家長介面風格): a plain insetGrouped system row.
    fileprivate func settingsCardRow(background: Color, cornerRadius: CGFloat = 16) -> some View {
        modifier(SettingsCardRowModifier(background: background, cornerRadius: cornerRadius))
    }
}

private struct SettingsCardRowModifier: ViewModifier {
    var background: Color
    var cornerRadius: CGFloat

    @Environment(\.parentUIStyle) private var parentStyle

    func body(content: Content) -> some View {
        if parentStyle == .classic {
            content
        } else {
            content
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .doodleCardStyle(background: background, cornerRadius: cornerRadius)
                .doodleListRow(vertical: 3)
        }
    }
}

// MARK: - Change PIN View

struct ChangePINView: View {
    let family: Family
    /// S2.1.1 forced-setup mode (used right after joining a family): skips
    /// the current-PIN step (the PIN is the known default), hides 取消 and
    /// blocks swipe-dismiss so the default "0000" can't survive a join.
    var isForcedSetup: Bool = false
    /// Invoked after the new PIN has been saved (forced mode uses this to
    /// clear the needs-setup flag).
    var onCompleted: (() -> Void)? = nil
    /// Subscribes this view to palette switches so the Color.app* snapshot
    /// aliases below re-resolve (see the reactivity note in ColorTheme.swift).
    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.dismiss) private var dismiss
    /// 1.13 (#9)：新 PIN 要明確 save()，不再只靠 autosave。
    @Environment(\.modelContext) private var modelContext
    @State private var currentPIN = ""
    @State private var newPIN = ""
    @State private var confirmPIN = ""
    @State private var showError = false
    @State private var errorMessage = ""
    @State private var step: Int // 0=verify current, 1=enter new, 2=confirm new

    init(family: Family, isForcedSetup: Bool = false, onCompleted: (() -> Void)? = nil) {
        self.family = family
        self.isForcedSetup = isForcedSetup
        self.onCompleted = onCompleted
        _step = State(initialValue: isForcedSetup ? 1 : 0)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 28) {
                Spacer()

                DoodleIconBadge(
                    systemName: step == 0 ? "lock.fill" : "lock.open.fill",
                    tint: theme.ink,
                    fill: theme.primary.opacity(0.5),
                    size: 74
                )

                Text(stepTitle)
                    .parentFont(.doodleTitle(24))
                    .parentInk()

                if isForcedSetup {
                    Text("你剛加入一個家庭。為保護家庭資料，請先設定這台裝置自己的家長 PIN。")
                        .parentFont(.doodleBody(14))
                        .parentInkSoft()
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                }

                // PIN dots（1.17 第 5 批：B／C 換 StylePINDots，兩條經典路原樣）
                DoodlePINDotsRow(filledCount: currentInput.count, legacyFill: theme.primary)

                if showError {
                    Text(errorMessage)
                        .parentFont(.doodleHandwrite(15))
                        .foregroundStyle(Color.appDanger)
                }

                // Number pad
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), spacing: 16) {
                    ForEach(1...9, id: \.self) { number in
                        DoodlePINPadKey(label: "\(number)") { appendDigit("\(number)") }
                    }
                    DoodlePINPadKey(label: "") { }.hidden()
                    DoodlePINPadKey(label: "0") { appendDigit("0") }
                    DoodlePINPadKey(label: "⌫") { deleteDigit() }
                }
                .padding(.horizontal, 40)

                Spacer()
            }
            .padding()
            .background { DoodlePaperBackground() }
            .navigationBarTitleDisplayMode(.inline)
            .parentToolbarBackground()
            .toolbar {
                if !isForcedSetup {
                    ToolbarItem(placement: .cancellationAction) {
                        DoodleToolbarTextButton(text: String(localized: "取消")) { dismiss() }
                    }
                }
            }
        }
        .interactiveDismissDisabled(isForcedSetup)
    }

    private var stepTitle: String {
        switch step {
        case 0: return String(localized: "輸入目前 PIN")
        case 1: return isForcedSetup ? String(localized: "設定家長 PIN") : String(localized: "輸入新 PIN")
        case 2: return String(localized: "再次確認新 PIN")
        default: return ""
        }
    }

    private var currentInput: String {
        switch step {
        case 0: return currentPIN
        case 1: return newPIN
        case 2: return confirmPIN
        default: return ""
        }
    }

    private func appendDigit(_ digit: String) {
        showError = false
        switch step {
        case 0:
            guard currentPIN.count < 4 else { return }
            currentPIN += digit
            if currentPIN.count == 4 {
                if family.verifyAndMigratePIN(currentPIN) {
                    step = 1
                } else {
                    showError = true
                    errorMessage = String(localized: "目前 PIN 碼錯誤")
                    currentPIN = ""
                }
            }
        case 1:
            guard newPIN.count < 4 else { return }
            newPIN += digit
            if newPIN.count == 4 { step = 2 }
        case 2:
            guard confirmPIN.count < 4 else { return }
            confirmPIN += digit
            if confirmPIN.count == 4 {
                if confirmPIN == newPIN {
                    if confirmPIN == "0000" {
                        // Forced setup exists to get OFF the default PIN —
                        // re-entering it would defeat the whole point.
                        // 1.13 (#9)：一般流程也不准設回 0000——設回預設值等於讓
                        // 下一次 join 再被強制改一次，也讓「預設 PIN」提示重新出現。
                        showError = true
                        errorMessage = String(localized: "請設定 0000 以外的 PIN")
                        newPIN = ""
                        confirmPIN = ""
                        step = 1
                    } else {
                        // 1.13 (#9)：明確儲存。失敗就留在畫面上重來、不呼叫
                        // onCompleted（強制流程靠它清 needsPINSetupAfterJoin）——
                        // 不能讓「以為設好了」的 PIN 只活在記憶體裡。失敗時把
                        // 雜湊與鹽還原，否則使用者看到「儲存失敗」後取消離開，
                        // 留在 context 裡的新 PIN 仍會被下一次 autosave 偷偷寫入。
                        let previousHash = family.parentPIN
                        let previousSalt = family.parentPINSalt
                        family.setPIN(newPIN)
                        do {
                            try modelContext.save()
                            onCompleted?()
                            dismiss()
                        } catch {
                            family.parentPIN = previousHash
                            family.parentPINSalt = previousSalt
                            showError = true
                            errorMessage = String(localized: "PIN 儲存失敗，請再試一次")
                            newPIN = ""
                            confirmPIN = ""
                            step = 1
                        }
                    }
                } else {
                    showError = true
                    errorMessage = String(localized: "兩次輸入不一致")
                    confirmPIN = ""
                }
            }
        default: break
        }
    }

    private func deleteDigit() {
        showError = false
        switch step {
        case 0: if !currentPIN.isEmpty { currentPIN.removeLast() }
        case 1: if !newPIN.isEmpty { newPIN.removeLast() }
        case 2: if !confirmPIN.isEmpty { confirmPIN.removeLast() }
        default: break
        }
    }
}

// MARK: - Edit Level View

struct EditLevelView: View {
    let level: LevelDefinition
    /// 1.13 (#6)：儲存成功後由設定頁立即推送同步。
    var onSaved: (() -> Void)? = nil
    /// Subscribes this view to palette switches so the Color.app* snapshot
    /// aliases below re-resolve (see the reactivity note in ColorTheme.swift).
    @Environment(\.doodleTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @State private var name: String = ""
    @State private var requiredStars: Int = 0
    @State private var iconName: String = "leaf"
    @State private var saveError: String?

    /// 其他階的門檻（不含自己）——驗證「嚴格遞增」用（1.13 #1）。
    private var siblingLadder: [(order: Int, requiredStars: Int)] {
        LevelDefinition.ladder(excluding: level, in: level.family?.levelDefinitions ?? [])
    }

    private var thresholdBounds: LevelDefinition.ThresholdBounds {
        LevelDefinition.thresholdBounds(forOrder: level.order, ladder: siblingLadder)
    }

    /// nil = 目前輸入的門檻合法。
    private var thresholdError: LevelDefinition.ThresholdError? {
        LevelDefinition.thresholdError(for: requiredStars, order: level.order, ladder: siblingLadder)
    }

    private func thresholdErrorMessage(_ error: LevelDefinition.ThresholdError) -> String {
        switch error {
        case .baseMustBeZero:
            return String(localized: "最低等級固定從 0 星開始，無法修改。")
        case .notAbovePrevious(let previous):
            return String(localized: "門檻必須大於上一級的 \(previous) 星")
        case .notBelowNext(let next):
            return String(localized: "門檻必須小於下一級的 \(next) 星")
        case .neighboursInverted(let previous, let next):
            return String(localized: "上一級（\(previous) 星）已不低於下一級（\(next) 星），請先修正相鄰等級。")
        }
    }

    private var thresholdHint: String {
        let bounds = thresholdBounds
        if let maximum = bounds.maximum {
            return String(localized: "可設定範圍：\(bounds.minimum)～\(maximum) 星")
        }
        return String(localized: "至少 \(bounds.minimum) 星")
    }

    /// Icon choices appropriate for a growth ladder.
    private let iconOptions = [
        "leaf", "leaf.fill", "tree", "tree.fill", "tree.circle.fill",
        "star.circle.fill", "sparkles", "flame.fill",
        "crown.fill", "trophy.fill"
    ]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DoodleFormCard(title: String(localized: "等級名稱")) {
                        TextField("例如：小種子", text: $name)
                            .parentFont(.doodleHandwrite(16))
                            .parentInk()
                            .doodleFieldBox(fill: theme.paper)
                    }
                    .doodleListRow()
                }

                Section {
                    DoodleFormCard(title: String(localized: "升級所需累積星數"), background: theme.paper) {
                        HStack(spacing: 10) {
                            TextField("星數", value: $requiredStars, format: .number)
                                .keyboardType(.numberPad)
                                .parentFont(.doodleDisplay(18))
                                .parentInk()
                                .doodleFieldBox(fill: theme.cream)
                                // 1.13 (#1)：order 0 存檔時本來就鎖 0，欄位不該還能打字。
                                .disabled(level.order == 0)
                            Text("星")
                                .parentFont(.doodleBody(14))
                                .parentInkSoft()
                        }
                        if level.order == 0 {
                            Text("最低等級固定從 0 星開始，無法修改。")
                                .parentFont(.doodleBody(13))
                                .parentInkSoft()
                        } else {
                            Stepper(value: $requiredStars, in: 1...9999, step: 1) {
                                Text("微調 (±1)")
                                    .parentFont(.doodleHandwrite(15))
                                    .parentInk()
                            }
                            // 1.13 (#1)：門檻必須依等級嚴格遞增——不合法就當場說明
                            // 並擋下儲存（以前只做 max(1, n)，可以存成 0/50/40/…）。
                            if let thresholdError {
                                Text(thresholdErrorMessage(thresholdError))
                                    .parentFont(.doodleBody(13))
                                    .foregroundStyle(Color.appDanger)
                                    .fixedSize(horizontal: false, vertical: true)
                            } else {
                                Text(thresholdHint)
                                    .parentFont(.doodleBody(13))
                                    .parentInkSoft()
                            }
                        }
                    }
                    .doodleListRow()
                }

                Section {
                    DoodleFormCard(title: String(localized: "圖示"), background: theme.paper) {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 5), spacing: 12) {
                            ForEach(iconOptions, id: \.self) { option in
                                Button {
                                    iconName = option
                                } label: {
                                    DoodleIconPickerCell(systemName: option, isSelected: iconName == option, size: 44)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .doodleListRow()
                }
            }
            .scrollContentBackground(.hidden)
            .background { DoodlePaperBackground() }
            .navigationTitle("編輯等級")
            .navigationBarTitleDisplayMode(.inline)
            .parentToolbarBackground()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    DoodleToolbarTextButton(text: String(localized: "取消")) { dismiss() }
                }
                ToolbarItem(placement: .principal) {
                    Text("編輯等級")
                        .parentFont(.doodleTitle(20))
                        .parentInk()
                }
                ToolbarItem(placement: .confirmationAction) {
                    DoodleToolbarTextButton(text: String(localized: "儲存"), fill: theme.gold) { save() }
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || thresholdError != nil)
                }
            }
            .parentTint()
            .onAppear {
                name = level.name
                requiredStars = level.requiredStars
                iconName = level.iconName
            }
            .alert("儲存失敗", isPresented: Binding(
                get: { saveError != nil },
                set: { if !$0 { saveError = nil } }
            )) {
                Button("確定", role: .cancel) { saveError = nil }
            } message: {
                Text("儲存資料時發生錯誤，請重試。")
            }
        }
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        // 1.13 (#1)：不合法的門檻不儲存（按鈕已 disabled，這裡是第二道防線）。
        guard !trimmed.isEmpty, thresholdError == nil else { return }
        level.name = trimmed
        // Order-0 tier is pinned at 0 so existing kids don't suddenly fall
        // off the bottom of the ladder.
        level.requiredStars = level.order == 0 ? 0 : max(1, requiredStars)
        level.iconName = iconName
        level.updatedAt = Date()
        do {
            try modelContext.save()
            onSaved?()
            dismiss()
        } catch {
            saveError = error.localizedDescription
        }
    }
}

// MARK: - Edit Parent View

struct EditParentView: View {
    let parent: UserProfile
    /// 1.13 (#6)：儲存成功後由設定頁立即推送同步。
    var onSaved: (() -> Void)? = nil
    /// Subscribes this view to palette switches so the doodle colors below
    /// re-resolve (see the reactivity note in ColorTheme.swift).
    @Environment(\.doodleTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    /// 1.13 (#6)：改完明確 save() 再同步，不再只靠 autosave。
    @Environment(\.modelContext) private var modelContext
    @State private var name: String = ""
    @State private var saveError: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DoodleFormCard(title: String(localized: "家長名稱")) {
                        TextField("名字", text: $name)
                            .parentFont(.doodleHandwrite(16))
                            .parentInk()
                            .doodleFieldBox(fill: theme.paper)
                    }
                    .doodleListRow()
                }
            }
            .scrollContentBackground(.hidden)
            .background { DoodlePaperBackground() }
            .navigationTitle("編輯家長")
            .navigationBarTitleDisplayMode(.inline)
            .parentToolbarBackground()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    DoodleToolbarTextButton(text: String(localized: "取消")) { dismiss() }
                }
                ToolbarItem(placement: .principal) {
                    Text("編輯家長")
                        .parentFont(.doodleTitle(20))
                        .parentInk()
                }
                ToolbarItem(placement: .confirmationAction) {
                    DoodleToolbarTextButton(text: String(localized: "儲存"), fill: theme.gold) { save() }
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear { name = parent.name }
            .alert("儲存失敗", isPresented: Binding(
                get: { saveError != nil },
                set: { if !$0 { saveError = nil } }
            )) {
                Button("確定", role: .cancel) { saveError = nil }
            } message: {
                Text("儲存資料時發生錯誤，請重試。")
            }
        }
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        parent.name = trimmed
        parent.updatedAt = Date()
        do {
            try modelContext.save()
            onSaved?()
            dismiss()
        } catch {
            saveError = error.localizedDescription
        }
    }
}

// MARK: - Edit Child View

struct EditChildView: View {
    let child: UserProfile
    /// 1.13 (#6)：儲存成功後由設定頁立即推送同步。
    var onSaved: (() -> Void)? = nil
    /// Subscribes this view to palette switches so the doodle colors below
    /// re-resolve (see the reactivity note in ColorTheme.swift).
    @Environment(\.doodleTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    /// 1.13 (#6)：改完明確 save() 再同步，不再只靠 autosave。
    @Environment(\.modelContext) private var modelContext
    @State private var name: String = ""
    @State private var selectedAvatar: String = ""
    @State private var hasBirthDate: Bool = false
    @State private var birthDate: Date = Date()
    @State private var gender: Gender?
    @State private var saveError: String?
    /// 1.17.1：「星星校正」兩步（PIN → 目標星數）。
    @State private var starCorrectionStep: StarCorrectionStep?
    @Query private var families: [Family]

    private let avatarOptions = ChildAvatarCatalog.options

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DoodleFormCard(title: String(localized: "名字")) {
                        TextField("小孩名字", text: $name)
                            .parentFont(.doodleHandwrite(16))
                            .parentInk()
                            .doodleFieldBox(fill: theme.paper)
                    }
                    .doodleListRow()
                }
                Section {
                    DoodleFormCard(title: String(localized: "頭像"), background: theme.paper) {
                        AvatarPickerGrid(
                            options: avatarOptions,
                            selection: $selectedAvatar
                        )
                    }
                    .doodleListRow()
                }
                ChildBirthdayFormSection(hasBirthDate: $hasBirthDate, birthDate: $birthDate)
                GenderPickerSection(gender: $gender)
                // 1.17.1：家長直接校正星星（以前沒有這個入口，只能靠上限 5 的每日完成獎勵補星）。
                // 星星不跟著右上角［儲存］：校正有自己的 PIN 與［套用］，套用當下就存檔並同步。
                ChildStarCorrectionSection(currentStars: child.currentStars) {
                    starCorrectionStep = .pin
                }
            }
            .scrollContentBackground(.hidden)
            .background { DoodlePaperBackground() }
            .navigationTitle("編輯小孩")
            .navigationBarTitleDisplayMode(.inline)
            .parentToolbarBackground()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    DoodleToolbarTextButton(text: String(localized: "取消")) { dismiss() }
                }
                ToolbarItem(placement: .principal) {
                    Text("編輯小孩")
                        .parentFont(.doodleTitle(20))
                        .parentInk()
                }
                ToolbarItem(placement: .confirmationAction) {
                    DoodleToolbarTextButton(text: String(localized: "儲存"), fill: theme.gold) { save() }
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .parentTint()
            .onAppear {
                name = child.name
                selectedAvatar = child.avatarName
                hasBirthDate = child.birthDate != nil
                birthDate = child.birthDate ?? Calendar.current.date(byAdding: .year, value: -5, to: Date()) ?? Date()
                gender = child.genderEnum
            }
            .alert("儲存失敗", isPresented: Binding(
                get: { saveError != nil },
                set: { if !$0 { saveError = nil } }
            )) {
                Button("確定", role: .cancel) { saveError = nil }
            } message: {
                Text("儲存資料時發生錯誤，請重試。")
            }
            .childStarCorrectionFlow(child: child, family: families.primary,
                                     step: $starCorrectionStep)
        }
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        child.name = trimmed
        child.avatarName = selectedAvatar
        child.birthDate = hasBirthDate ? birthDate : nil
        child.genderEnum = gender
        child.updatedAt = Date()
        do {
            try modelContext.save()
            onSaved?()
            dismiss()
        } catch {
            saveError = error.localizedDescription
        }
    }
}

/// Shared 生日 form section — doodle card with the birth-date toggle and
/// picker, used by both AddChildView and EditChildView.
struct ChildBirthdayFormSection: View {
    @Binding var hasBirthDate: Bool
    @Binding var birthDate: Date

    @Environment(\.doodleTheme) private var theme

    var body: some View {
        Section {
            DoodleFormCard(title: String(localized: "生日")) {
                Toggle(isOn: $hasBirthDate) {
                    Text("設定出生年月日")
                        .parentFont(.doodleHandwrite(16))
                        .parentInk()
                }
                .tint(theme.primary)
                if hasBirthDate {
                    DatePicker(
                        "出生日期",
                        selection: $birthDate,
                        in: ...Date(),
                        displayedComponents: .date
                    )
                    .parentFont(.doodleHandwrite(16))
                    .parentInk()
                    .tint(theme.primary)
                }
            }
            .doodleListRow()
        }
    }
}

/// Shared 性別 form section (S3.1.2). Kept as its own small view so the
/// SettingsView forms stay type-checker friendly. Percentiles in the growth
/// feature need it; 未設定 keeps working with charts hidden.
struct GenderPickerSection: View {
    @Binding var gender: Gender?

    @Environment(\.doodleTheme) private var theme

    var body: some View {
        Section {
            DoodleFormCard(title: String(localized: "性別"), background: theme.paper) {
                DoodleSegmentedPicker(
                    options: [
                        (Gender?.none, String(localized: "未設定")),
                        (Gender?.some(.female), Gender.female.displayName),
                        (Gender?.some(.male), Gender.male.displayName)
                    ],
                    selection: $gender
                )
                Text("用於成長紀錄的 WHO 生長百分位比對。")
                    .parentFont(.doodleBody(13))
                    .parentInkSoft()
            }
            .doodleListRow()
        }
    }
}

// MARK: - Add Child View

struct AddChildView: View {
    let family: Family
    /// 1.13 (#6)：新增成功後由設定頁立即推送同步。
    var onSaved: (() -> Void)? = nil
    /// Subscribes this view to palette switches so the doodle colors below
    /// re-resolve (see the reactivity note in ColorTheme.swift).
    @Environment(\.doodleTheme) private var theme
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var selectedAvatar = "figure.child"
    @State private var hasBirthDate = false
    @State private var birthDate: Date = Calendar.current.date(byAdding: .year, value: -5, to: Date()) ?? Date()
    @State private var gender: Gender?
    @State private var saveError: String?

    private let avatarOptions = ChildAvatarCatalog.options

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DoodleFormCard(title: String(localized: "名字")) {
                        TextField("小孩名字", text: $name)
                            .parentFont(.doodleHandwrite(16))
                            .parentInk()
                            .doodleFieldBox(fill: theme.paper)
                    }
                    .doodleListRow()
                }
                Section {
                    DoodleFormCard(title: String(localized: "頭像"), background: theme.paper) {
                        AvatarPickerGrid(
                            options: avatarOptions,
                            selection: $selectedAvatar
                        )
                    }
                    .doodleListRow()
                }
                ChildBirthdayFormSection(hasBirthDate: $hasBirthDate, birthDate: $birthDate)
                GenderPickerSection(gender: $gender)
            }
            .scrollContentBackground(.hidden)
            .background { DoodlePaperBackground() }
            .navigationTitle("新增小孩")
            .navigationBarTitleDisplayMode(.inline)
            .parentToolbarBackground()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    DoodleToolbarTextButton(text: String(localized: "取消")) { dismiss() }
                }
                ToolbarItem(placement: .principal) {
                    Text("新增小孩")
                        .parentFont(.doodleTitle(20))
                        .parentInk()
                }
                ToolbarItem(placement: .confirmationAction) {
                    DoodleToolbarTextButton(text: String(localized: "新增"), fill: theme.gold) {
                        addChild()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .parentTint()
            .alert("儲存失敗", isPresented: Binding(
                get: { saveError != nil },
                set: { if !$0 { saveError = nil } }
            )) {
                Button("重試") { addChild() }
                Button("取消", role: .cancel) { saveError = nil }
            } message: {
                Text("儲存資料時發生錯誤，請重試。")
            }
        }
    }

    private func addChild() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }

        let child = UserProfile(
            family: family,
            name: trimmed,
            role: .child,
            avatarName: selectedAvatar,
            birthDate: hasBirthDate ? birthDate : nil
        )
        child.genderEnum = gender
        modelContext.insert(child)

        let streak = StreakRecord(child: child)
        modelContext.insert(streak)

        // Assign default tasks (stable keys, not titles — titles become
        // locale-dependent in 1.10; a renamed built-in still matches).
        for key in DataSeeder.defaultChildTaskKeys {
            if let template = (family.taskTemplates ?? []).first(where: { $0.builtinKey == key }) {
                let assignment = TaskAssignment(
                    template: template,
                    assignedTo: child,
                    recurrenceRule: .daily
                )
                modelContext.insert(assignment)
            }
        }

        do {
            try modelContext.save()
            TaskSchedulerService.reconcileAssignments(in: modelContext, for: family)
            TaskSchedulerService.generateTodaysTasks(in: modelContext, for: family)
            onSaved?()
            dismiss()
        } catch {
            saveError = error.localizedDescription
        }
    }
}

// MARK: - Terms of Use View

struct TermsOfUseView: View {
    /// Subscribes this view to palette switches so the doodle colors below
    /// re-resolve (see the reactivity note in ColorTheme.swift).
    @Environment(\.doodleTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("使用條款")
                            .parentFont(.doodleTitle(26))
                            .parentInk()
                        Text("最後更新日期：2026 年 4 月")
                            .parentFont(.doodleBody(13))
                            .parentInkSoft()
                    }

                    VStack(alignment: .leading, spacing: 16) {
                        termsSection(
                            title: String(localized: "1. 接受條款"),
                            body: String(localized: "使用本 App 即表示你同意遵守以下條款。若不同意，請停止使用本 App。")
                        )

                        termsSection(
                            title: String(localized: "2. 使用範圍"),
                            body: String(localized: "本 App 為家庭內部使用的任務管理工具。請家長負責設定 PIN 碼並妥善保管，避免兒童在未經允許下變更設定或兌換獎勵。")
                        )

                        termsSection(
                            title: String(localized: "3. 資料責任"),
                            body: String(localized: "你需自行負責備份重要資料。我們不保證 iCloud 同步或資料持久儲存，建議定期在家長裝置上確認資料完整性。")
                        )

                        termsSection(
                            title: String(localized: "4. 免責聲明"),
                            body: String(localized: "本 App 依「現狀」提供，不提供任何明示或暗示的保證。在法律允許的最大範圍內，開發者不對任何直接或間接損失負責。")
                        )

                        termsSection(
                            title: String(localized: "5. 條款變更"),
                            body: String(localized: "我們可能會不定期更新本條款。變更後繼續使用 App 即表示你接受新條款。")
                        )
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .doodleCardStyle(background: theme.paper)
                    .doodleShadowOffsetPadding()
                }
                .padding(20)
            }
            .background { DoodlePaperBackground() }
            .navigationBarTitleDisplayMode(.inline)
            .parentToolbarBackground()
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text("使用條款")
                        .parentFont(.doodleTitle(20))
                        .parentInk()
                }
                ToolbarItem(placement: .confirmationAction) {
                    DoodleToolbarTextButton(text: String(localized: "完成"), fill: theme.gold) { dismiss() }
                }
            }
        }
    }

    private func termsSection(title: String, body text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .parentFont(.doodleHeadline(17))
                .parentInk()
            Text(text)
                .parentFont(.doodleBody(15))
                .parentInk(0.85)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Verify PIN for Delete

/// Secondary PIN verification required before wiping all family data.
/// Mirrors `PINEntryView`'s UX (cooldown + hard lockout) but is scoped to
/// one destructive action and hands control back via `onVerified`.
struct VerifyDeletePINView: View {
    let family: Family
    /// 1.16：依刪除動作說明（刪除整個家庭／清除這台裝置）。
    var prompt: String = String(localized: "刪除整個家庭前，請再次輸入家長 PIN。")
    let onVerified: () -> Void
    /// Subscribes this view to palette switches so the Color.app* snapshot
    /// aliases below re-resolve (see the reactivity note in ColorTheme.swift).
    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.dismiss) private var dismiss

    @State private var pin = ""
    @State private var showError = false
    @State private var attempts = 0
    @State private var lockedUntil: Date?
    @State private var isPermanentlyLocked = false
    @State private var cooldownSecondsLeft = 0
    private let cooldownTimer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private var isInputDisabled: Bool {
        isPermanentlyLocked || lockedUntil != nil
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 22) {
                Spacer()

                DoodleIconBadge(
                    systemName: isPermanentlyLocked ? "lock.slash.fill" : "exclamationmark.shield.fill",
                    tint: theme.ink,
                    fill: theme.red.opacity(0.65),
                    size: 74
                )

                VStack(spacing: 8) {
                    Text("確認家長身份")
                        .parentFont(.doodleTitle(24))
                        .parentInk()
                    Text(prompt)
                        .parentFont(.doodleBody(14))
                        .parentInkSoft()
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                }

                // 1.17 第 5 批：B／C 換 StylePINDots（危險色），兩條經典路原樣。
                DoodlePINDotsRow(filledCount: pin.count, legacyFill: Color.appDanger, danger: true)
                    .padding(.vertical, 8)

                if isPermanentlyLocked {
                    VStack(spacing: 4) {
                        Text("PIN 已鎖定")
                            .parentFont(.doodleHandwrite(16))
                            .foregroundStyle(Color.appDanger)
                        Text("請關閉後重新開啟以解鎖")
                            .parentFont(.doodleBody(13))
                            .parentInkSoft()
                    }
                } else if let unlockAt = lockedUntil {
                    VStack(spacing: 4) {
                        Text("輸入錯誤次數過多")
                            .parentFont(.doodleHandwrite(16))
                            .foregroundStyle(Color.appDanger)
                        Text("請等待 \(cooldownSecondsLeft) 秒後重試")
                            .parentFont(.doodleBody(14))
                            .foregroundStyle(Color.appDanger)
                            .monospacedDigit()
                    }
                    .onAppear { cooldownSecondsLeft = max(0, Int(unlockAt.timeIntervalSinceNow)) }
                } else if showError {
                    Text("PIN 碼錯誤，請重試（剩餘嘗試：\(5 - attempts)）")
                        .parentFont(.doodleHandwrite(15))
                        .foregroundStyle(Color.appDanger)
                }

                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), spacing: 16) {
                    ForEach(1...9, id: \.self) { number in
                        DoodlePINPadKey(label: "\(number)") {
                            appendDigit("\(number)")
                        }
                        .disabled(isInputDisabled)
                    }
                    DoodlePINPadKey(label: "") { }.hidden()
                    DoodlePINPadKey(label: "0") { appendDigit("0") }
                        .disabled(isInputDisabled)
                    DoodlePINPadKey(label: "⌫") { deleteDigit() }
                        .disabled(isInputDisabled)
                }
                .padding(.horizontal, 40)

                Spacer()
            }
            .padding()
            .background { DoodlePaperBackground() }
            .navigationBarTitleDisplayMode(.inline)
            .parentToolbarBackground()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    DoodleToolbarTextButton(text: String(localized: "取消")) { dismiss() }
                }
            }
            .onReceive(cooldownTimer) { _ in
                guard let unlockAt = lockedUntil else { return }
                let remaining = Int(unlockAt.timeIntervalSinceNow)
                if remaining <= 0 {
                    lockedUntil = nil
                    cooldownSecondsLeft = 0
                    showError = false
                } else {
                    cooldownSecondsLeft = remaining
                }
            }
        }
    }

    private func appendDigit(_ digit: String) {
        guard !isInputDisabled, pin.count < 4 else { return }
        pin += digit
        showError = false
        if pin.count == 4 { verifyPIN() }
    }

    private func deleteDigit() {
        guard !isInputDisabled, !pin.isEmpty else { return }
        pin.removeLast()
        showError = false
    }

    private func verifyPIN() {
        if family.verifyAndMigratePIN(pin) {
            onVerified()
            dismiss()
        } else {
            showError = true
            pin = ""
            attempts += 1
            if attempts >= 5 {
                isPermanentlyLocked = true
            } else if attempts >= 3 {
                lockedUntil = Date().addingTimeInterval(30)
                cooldownSecondsLeft = 30
            }
        }
    }
}

// MARK: - Family Snapshot
// The snapshot DTO (FamilySnapshotData, schema v4) lives in
// Services/SnapshotSchema.swift; the merge/apply engine lives in
// Services/SnapshotMergeService.swift. The 1.7-era wholesale
// delete-and-recreate `applyFamilySnapshot` is gone — every import path
// (cloud sync, join, file import) now merges.

// MARK: - FileDocument wrapper for export

import UniformTypeIdentifiers

struct FamilyExportDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

// MARK: - 設定頁各區塊（1.17.0 (2) 主執行緒堆疊溢位修正）
//
// 1.17.0 (1) 在真機（主執行緒堆疊只有 1 MB；模擬器 8 MB）一進家長頁就當機：`listWithSheet` 的
// ScrollViewReader closure 把十個 `some View` section 的完整 view 值全部攤在自己的堆疊上（`some View`
// 計算屬性會整個攤進外層型別），再加上 runtime 第一次用 mangled name 實例化這個超深型別時的遞迴，
// 在 iOS 27 TabView 於家長頁第一次渲染就建立每個分頁的 NavigationStack 時撞上 guard page。
// 每個區塊改成獨立的 struct 之後，List 的 TupleView 只存這些小 struct 的值（幾個 Binding／let），
// 區塊內容要等 SwiftUI 各自呼叫 body 時才在另一個較小的 frame 產生。
// 內容、修飾子順序與 1.17.0 (1) 逐一相同；動作函式仍留在 SettingsView，用 closure 傳進來。

/// Soft trailing chevron for tappable settings rows.
private struct SettingsRowChevron: View {
    var body: some View {
        Image(systemName: "chevron.right")
            .font(.caption.weight(.bold))
            .parentInkSoft(0.7)
    }
}

// MARK: Appearance Section (doodle theme palette + parent UI style)

private struct SettingsAppearanceSection: View {
    var body: some View {
        Section {
            // The switchers already carry their own doodle card; the
            // list-row treatment just floats them on the ruled paper.
            // (In classic mode both fall back to plain grouped rows.)
            //
            // 1.17（DESIGN_1.17_STYLES.md §4.4）：1.8 的 ParentStyleSwitcher（手繪／
            // 經典兩張卡）換成三選一的 VisualStyleSwitcher——糖果貼紙／清爽繪本／
            // 經典簡約，寫進這個家長自己的 `visualStyle.<ownerID>`。選經典簡約時
            // ParentTabView 照舊注入 `\.parentUIStyle = .classic`，整個家長端走原生畫法。
            VisualStyleSwitcher(
                choices: VisualStyle.parentChoices,
                title: "家長畫面風格",
                caption: nil,
                footnote: "只改變你自己的畫面；每個小孩在自己的「我的」頁各自選。"
            )
            .doodleListRow()
            DoodlePaletteSwitcher()
                .doodleListRow()
        } header: {
            DoodleSectionHeader(text: String(localized: "外觀"))
        }
    }
}

// MARK: PIN Section

private struct SettingsPINSection: View {
    @Binding var activeSheet: ActiveSheet?
    @Environment(\.doodleTheme) private var theme

    var body: some View {
        Section {
            Button {
                activeSheet = .changePIN
            } label: {
                DoodleSettingsRow(
                    icon: "lock.rotation",
                    iconFill: theme.purple.opacity(0.55),
                    title: String(localized: "變更 PIN 碼")
                ) {
                    SettingsRowChevron()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .settingsCardRow(background: theme.paper)
        } header: {
            DoodleSectionHeader(text: String(localized: "家長 PIN 碼"))
        }
    }
}

// MARK: Children Section

private struct SettingsChildrenSection: View {
    let children: [UserProfile]
    @Binding var activeSheet: ActiveSheet?
    @Binding var childToDelete: UserProfile?
    @Binding var showDeleteConfirm: Bool
    @Environment(\.doodleTheme) private var theme

    /// Small avatar thumbnail for the children list — prefers the picked
    /// photo (clipped to a circle) and falls back to the SF Symbol icon.
    @ViewBuilder
    private func childAvatarThumb(_ child: UserProfile) -> some View {
        if let data = child.avatarImageData, let uiImage = UIImage(data: data) {
            Image(uiImage: uiImage)
                .resizable()
                .scaledToFill()
                .clipShape(Circle())
        } else {
            Image(storedSymbol: child.avatarName)
                .foregroundStyle(Color.appPrimary)
        }
    }

    var body: some View {
        Section {
            // 1.17.4 D3：重複資料的合併卡（沒有重複時什麼都不畫）。
            DuplicateMergeCard()
                .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
                .listRowBackground(Color.clear)
            // 1.17.5：主家庭內重複的範本／獎勵／指派（已經合併過的家庭用這張；沒有重複時什麼都不畫）。
            DuplicateCatalogCard()
                .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
                .listRowBackground(Color.clear)
            ForEach(Array(children.enumerated()), id: \.element.id) { index, child in
                HStack(spacing: 12) {
                    childAvatarThumb(child)
                        .frame(width: 34, height: 34)
                        // 1.17 第 5 批：B／C 淡底圓、沒有墨框（兩條經典路原樣，見 StyleComponents）。
                        .doodleAvatarRing()
                    VStack(alignment: .leading, spacing: 2) {
                        Text(child.name)
                            .parentFont(.doodleHandwrite(16))
                            .parentInk()
                        Text("\(child.levelName) · \(child.currentStars) 星")
                            .parentFont(.doodleBody(12))
                            .parentInkSoft()
                    }
                    Spacer()
                    Button {
                        activeSheet = .editChild(child)
                    } label: {
                        Image(systemName: "pencil.circle")
                            .font(.title3)
                            .parentInkSoft()
                    }
                    .buttonStyle(.plain)

                    if children.count > 1 {
                        Button {
                            childToDelete = child
                            showDeleteConfirm = true
                        } label: {
                            Image(systemName: "trash.circle")
                                .font(.title3)
                                .foregroundStyle(Color.appDanger)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .settingsCardRow(background: index.isMultiple(of: 2) ? theme.paper : theme.cream)
            }

            if children.count < 4 {
                Button {
                    activeSheet = .addChild
                } label: {
                    DoodleSettingsRow(
                        icon: "plus",
                        iconFill: theme.gold,
                        title: String(localized: "新增小孩")
                    ) {
                        EmptyView()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .settingsCardRow(background: theme.paper)
            }
        } header: {
            DoodleSectionHeader(text: String(localized: "小孩管理"))
        }
    }
}

// MARK: Level (成長等級) Section

private struct SettingsLevelSection: View {
    let levels: [LevelDefinition]
    @Binding var activeSheet: ActiveSheet?
    @Environment(\.doodleTheme) private var theme

    var body: some View {
        Section {
            ForEach(Array(levels.enumerated()), id: \.element.id) { index, level in
                Button {
                    activeSheet = .editLevel(level)
                } label: {
                    DoodleSettingsRow(
                        icon: level.iconName,
                        iconFill: theme.lime.opacity(0.6),
                        title: level.name,
                        subtitle: String(localized: "\(level.requiredStars) 星升級")
                    ) {
                        Image(systemName: "pencil.circle")
                            .font(.title3)
                            .parentInkSoft()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .settingsCardRow(background: index.isMultiple(of: 2) ? theme.paper : theme.cream)
            }
        } header: {
            DoodleSectionHeader(text: String(localized: "成長等級"))
        } footer: {
            DoodleSectionFooter(text: String(localized: "調整小孩成長樹等級的名稱和升級所需累積星數。"))
        }
    }
}

// MARK: Parent / Sharing Section

private struct SettingsParentSection: View {
    let familyCode: String
    let isDeletingAll: Bool
    let parents: [UserProfile]
    let hasRecentDeletions: Bool
    @Binding var activeSheet: ActiveSheet?
    @Binding var joinCode: String
    @Binding var showJoinAlert: Bool
    @Binding var showNewCodeConfirm: Bool
    @Binding var showLeaveFirstAlert: Bool
    @Binding var showClearOverridePIN: Bool
    @Binding var showFamilyMembers: Bool
    @Binding var showRemovedPage: Bool
    @Binding var showRecentDeletions: Bool
    @Binding var recentDeletionsModel: RecentDeletionsModel?
    let syncAfterEdit: () -> Void
    let openActivationReview: () -> Void
    @Environment(\.doodleTheme) private var theme
    private var syncService: CloudKitSyncService { .shared }

    // 內容放在 `parentSection`、文案函式用 `Self.`：名稱與 1.17.0 (1) 相同，
    // TwoWaySyncScreenWiringTests 靠這些原始碼字面定位與檢查接線。
    var body: some View { parentSection }

    private static func parentSectionFooter(twoWaySyncActive: Bool) -> String {
        SettingsView.parentSectionFooter(twoWaySyncActive: twoWaySyncActive)
    }
    private static var familyCodeMissingMessage: String { SettingsView.familyCodeMissingMessage }
    private static func familyMembersSubtitle(active: Int, pending: Int) -> String {
        SettingsView.familyMembersSubtitle(active: active, pending: pending)
    }

    private var parentSection: some View {
        Section {
            familyCodeRow
            inviteAndJoinRows
            SettingsSyncStatusCard(
                showClearOverridePIN: $showClearOverridePIN,
                openActivationReview: openActivationReview
            )
            // 1.17 PR7（§3.4）：建立者路線跑過（creatorRoster 只有它會設）才有「家庭成員」。
            // 開關關閉時 creatorRoster 永遠 nil → 這一列一行都不長（鐵則 1）。
            if syncService.creatorRoster != nil {
                familyMembersRow
            }
            // 實測前必修 B：建立者替這台取名——「最近刪除」的「完整資料存在『X』」靠它（不再寫真實裝置名）。
            // 只有建立者路線才有（`twoWaySyncRoute` 開關關閉時永遠 nil → 這一列一行都不長）。
            if syncService.twoWaySyncRoute == .creator {
                CreatorDeviceNameRow(code: familyCode)
                    .settingsCardRow(background: theme.paper)
            }
            // 1.17 PR7 驗收必修 3（§2.4）：成員自己取暱稱——建立者的核准卡、「由 X 發起」與刪除
            // 橫幅都靠它認人。只有成員路線才有（`twoWaySyncRoute` 開關關閉時永遠 nil）；被移出後不給。
            if syncService.twoWaySyncRoute == .member, !syncService.memberRemovedFromFamily {
                MemberNicknameRow(code: familyCode, onSaved: syncAfterEdit)
                    .settingsCardRow(background: theme.paper)
            }
            // 1.17 PR7（§6.2「之後可以從設定頁重新進入」）：有修改要檢視時的常駐入口。第一次是
            // ParentTabView 自動跳出（必修 5），這一列開同一個全螢幕（`openActivationReview`）。
            if syncService.memberNeedsActivationReview {
                activationReviewRow
            }
            // 1.17 PR7（§3.5）：被移出、按過「保留離線副本」之後可重新進入全螢幕頁。
            if syncService.memberRemovedFromFamily && RemovedNoticeAcknowledged.isAcknowledged(code: familyCode) {
                removedNoticeRow
            }
            parentRows
            if hasRecentDeletions {
                recentDeletionsRow
            }
        } header: {
            DoodleSectionHeader(text: String(localized: "家長帳號共享"))
        } footer: {
            DoodleSectionFooter(text: Self.parentSectionFooter(twoWaySyncActive: twoWayFooterActive))
        }
    }

    /// footer 換成雙向說明的條件：這台**真的**在雙向同步——建立者路線，或成員已經完成 §6、沒在等建立者
    /// 更新、沒被移出。等建立者更新或還沒做 §6 檢視時，「用代碼加入的家長所做的修改，目前只保存在自己的
    /// 裝置」仍然是事實（成員狀態卡也這樣講），照舊用 1.16 的原句。開關關閉時 `twoWaySyncRoute` 是 nil。
    private var twoWayFooterActive: Bool {
        switch syncService.twoWaySyncRoute {
        case .creator?:
            return true
        case .member?:
            return !syncService.memberWaitingForCreatorUpgrade
                && !syncService.memberNeedsActivationReview
                && !syncService.memberRemovedFromFamily
        default:
            return false
        }
    }

    /// Family code — display and copy. WP1：代碼空白（而且不是刪除進行中）→「家庭代碼遺失」卡。
    @ViewBuilder
    private var familyCodeRow: some View {
        if familyCode.isEmpty && !isDeletingAll && WholeFamilyDeletionJournal.pending() == nil {
            familyCodeMissingRows
        } else {
            familyCodeValueRow
        }
    }

    /// WP1 item 4：本機有家庭、卻沒有家庭代碼（重新安裝、同 Apple ID 的新裝置、保留資料離開了
    /// 家庭）。不自動產生新代碼——讓使用者輸入原本的代碼（合併回原本的家庭），或明確建立新的。
    @ViewBuilder
    private var familyCodeMissingRows: some View {
        DoodleSettingsRow(
            icon: "questionmark.circle.fill",
            iconFill: theme.orange.opacity(0.55),
            title: String(localized: "家庭代碼遺失"),
            // 1.17.4 審查 P3-10：同 Apple ID 等鏡射停在「另一個家庭」時，把原因顯示在這張卡上。
            subtitle: SameAppleIDJoin.pendingNotice() ?? Self.familyCodeMissingMessage
        ) {
            EmptyView()
        }
        .settingsCardRow(background: theme.cream)
        .id("settingsFamilyCode")

        Button {
            joinCode = ""
            showJoinAlert = true
        } label: {
            DoodleSettingsRow(
                icon: "link",
                iconFill: theme.blue.opacity(0.55),
                title: String(localized: "輸入原本的家庭代碼")
            ) {
                SettingsRowChevron()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(syncService.isSyncing)
        .settingsCardRow(background: theme.paper)

        Button {
            showNewCodeConfirm = true
        } label: {
            DoodleSettingsRow(
                icon: "plus.circle",
                iconFill: theme.blue.opacity(0.55),
                title: String(localized: "建立新的家庭代碼")
            ) {
                SettingsRowChevron()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .settingsCardRow(background: theme.paper)
    }

    private var familyCodeValueRow: some View {
        familyCodeValueContent
            .id("settingsFamilyCode")
    }

    private var familyCodeValueContent: some View {
        DoodleSettingsRow(
            icon: "person.2.fill",
            iconFill: theme.blue.opacity(0.55),
            title: String(localized: "家庭代碼")
        ) {
            if familyCode.isEmpty {
                // 刪除整個家庭進行中：代碼已先清掉（記在進行中紀錄）。
                Text(verbatim: "—")
                    .parentFont(.doodleBody(14))
                    .parentInkSoft()
            } else {
                Text(familyCode)
                    .font(.system(.subheadline, design: .monospaced))
                    .fontWeight(.semibold)
                    .parentInk()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Button {
                    UIPasteboard.general.string = familyCode
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.subheadline.weight(.semibold))
                        .parentInkSoft()
                }
                .buttonStyle(.plain)
            }
        }
        .settingsCardRow(background: theme.cream)
    }

    @ViewBuilder
    private var inviteAndJoinRows: some View {
        // Invite via share sheet
        if !familyCode.isEmpty {
            ShareLink(
                item: String(localized: "使用點點任務 App 加入我們的家庭！代碼：\(familyCode)\n下載 App：https://apps.apple.com/app/id6762136582"),
                subject: Text("點點任務家庭邀請")
            ) {
                DoodleSettingsRow(
                    icon: "square.and.arrow.up",
                    iconFill: theme.blue.opacity(0.55),
                    title: String(localized: "邀請另一位家長")
                ) {
                    SettingsRowChevron()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .settingsCardRow(background: theme.paper)
        }

        // Join a different family — WP1 item 6（審查 snapshot A11）：本機已有家庭時不能直接加入
        // （會把對方快照合併進這台的家庭：同名的孩子被併成一位、兩家資料混在一起、這台的資料
        // 還會推進對方的家庭），改成說明要先離開。代碼遺失時改由上面的卡片「輸入原本的家庭代碼」。
        if !familyCode.isEmpty {
            Button {
                showLeaveFirstAlert = true
            } label: {
                DoodleSettingsRow(
                    icon: "link.badge.plus",
                    iconFill: theme.blue.opacity(0.55),
                    title: String(localized: "加入其他家庭代碼")
                ) {
                    SettingsRowChevron()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .settingsCardRow(background: theme.paper)
        }
    }

    /// Parents list (editable).
    private var parentRows: some View {
        ForEach(parents, id: \.id) { parent in
            DoodleSettingsRow(
                icon: "person.fill",
                iconFill: theme.orange.opacity(0.55),
                title: parent.name
            ) {
                Button {
                    activeSheet = .editParent(parent)
                } label: {
                    Image(systemName: "pencil.circle")
                        .font(.title3)
                        .parentInkSoft()
                }
                .buttonStyle(.plain)
            }
            .settingsCardRow(background: theme.paper)
        }
    }

    /// 1.17 PR7（§3.4）：「家庭成員」入口列。右側：成員數＋等待允許數（pending > 0 加提示點）。
    private var familyMembersRow: some View {
        let roster = FamilyRoster(syncService.creatorRoster)
        let active = roster.members.filter { $0.status == MemberRosterStatus.active }.count
        let pending = roster.members.filter { $0.status == MemberRosterStatus.pending }.count
        return Button {
            showFamilyMembers = true
        } label: {
            DoodleSettingsRow(
                icon: "person.2.badge.gearshape.fill",
                iconFill: theme.blue.opacity(0.55),
                title: String(localized: "家庭成員"),
                subtitle: Self.familyMembersSubtitle(active: active, pending: pending)
            ) {
                if pending > 0 {
                    Circle()
                        .fill(theme.orange)
                        .frame(width: 10, height: 10)
                        .accessibilityLabel(String(localized: "\(pending) 位等待允許"))
                }
                SettingsRowChevron()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .settingsCardRow(background: theme.paper)
    }

    /// 1.17 PR7（§6.2）：檢視入口。全螢幕由 ParentTabView 呈現（和自動跳出共用同一個旗標）。
    private var activationReviewRow: some View {
        Button {
            openActivationReview()
        } label: {
            DoodleSettingsRow(
                icon: "arrow.triangle.2.circlepath.icloud.fill",
                iconFill: theme.orange.opacity(0.55),
                title: String(localized: "開始雙向同步（有修改要先檢視）")
            ) {
                SettingsRowChevron()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .settingsCardRow(background: theme.cream)
    }

    /// 1.17 PR7（§3.5）：「已被移出（保留離線副本）」——重新打開全螢幕頁。
    private var removedNoticeRow: some View {
        Button {
            showRemovedPage = true
        } label: {
            DoodleSettingsRow(
                icon: "person.crop.circle.badge.xmark",
                iconFill: theme.orange.opacity(0.55),
                title: String(localized: "已被移出（保留離線副本）")
            ) {
                SettingsRowChevron()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .settingsCardRow(background: theme.cream)
    }

    /// 右側數字：延遲發布中 ＋ 還沒決定的紀錄。
    private var recentDeletionsPendingCount: Int {
        let heldIds = Set(syncService.creatorHeldDeletions.map { $0.childId.uuidString })
        let undecided = syncService.creatorDeletionLog.filter { entry in
            entry.decision == nil && entry.kind != DeletionLogEntry.starsClampedKind
                && !heldIds.contains(entry.entityId.uppercased())
        }
        return heldIds.count + undecided.count
    }

    /// 「最近刪除（30 天）」入口（家庭成員列的下方）。
    private var recentDeletionsRow: some View {
        Button {
            recentDeletionsModel = syncService.makeRecentDeletionsModel(code: familyCode)
            showRecentDeletions = true
        } label: {
            DoodleSettingsRow(
                icon: "clock.arrow.circlepath",
                iconFill: theme.orange.opacity(0.55),
                title: String(localized: "最近刪除（30 天）")
            ) {
                if recentDeletionsPendingCount > 0 {
                    Text("\(recentDeletionsPendingCount)")
                        .parentFont(.doodleBody(14))
                        .parentInkSoft()
                }
                SettingsRowChevron()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .settingsCardRow(background: theme.paper)
    }
}

/// Public-DB sync status (+ error / needs-upgrade notes on the same card).
private struct SettingsSyncStatusCard: View {
    @Binding var showClearOverridePIN: Bool
    let openActivationReview: () -> Void
    @Environment(\.doodleTheme) private var theme
    private var syncService: CloudKitSyncService { .shared }

    /// 1.17：這台是用代碼加入、寫回被拒的家長（有真正的錯誤時紅字優先；需要更新 App 時
    /// 下載已經停了，「建立家庭的裝置所做的變更會同步到這台」不成立，也不顯示）。
    private var showsMemberUploadNote: Bool {
        syncService.memberUploadNotAllowed && syncService.syncError == nil && !syncService.syncBlockedNeedsUpgrade
    }

    /// 雲端共享卡右側的時間：成員寫回被拒時顯示最後一次成功下載同步的時間。
    private var syncStatusTime: Date? {
        showsMemberUploadNote ? syncService.lastDownloadSyncTime : syncService.lastSyncTime
    }

    // 內容放在 `syncStatusCard`、文案用 `Self.`：名稱與 1.17.0 (1) 相同（TwoWaySyncScreenWiringTests 釘這一段）。
    var body: some View { syncStatusCard }

    private static func debugOverrideStallText(_ stall: DebugOverrideStall) -> String {
        SettingsView.debugOverrideStallText(stall)
    }
    private static var clearOverrideReopenNote: String { SettingsView.clearOverrideReopenNote }
    private static func timeText(_ date: Date) -> String { SettingsView.timeText(date) }

    private var syncStatusCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            DoodleSettingsRow(
                icon: syncService.isSyncing ? "icloud.fill" : (showsMemberUploadNote ? "icloud.and.arrow.down" : "checkmark.icloud"),
                iconFill: syncService.syncError != nil || syncService.debugOverrideStall != nil
                    ? theme.red.opacity(0.7)
                    : (showsMemberUploadNote ? theme.blue.opacity(0.55) : theme.green.opacity(0.6)),
                title: syncService.isSyncing ? String(localized: "同步中…") : String(localized: "雲端共享")
            ) {
                if syncService.isSyncing {
                    ProgressView().controlSize(.small).tint(theme.inkSoft)
                } else if let t = syncStatusTime {
                    Text(t.formatted(date: .omitted, time: .shortened))
                        .parentFont(.doodleBody(13))
                        .parentInkSoft()
                }
            }

            // 實測前必修第二輪（建議二）：這台存了同步實驗室的開關覆寫，這一輪卻讀不到安裝環境或 Apple ID——
            // 整輪沒有同步。只有存過覆寫值的裝置才可能出現（App Store 使用者永遠是 nil，這一格不存在）。
            if let stall = syncService.debugOverrideStall {
                Text(Self.debugOverrideStallText(stall))
                    .parentFont(.doodleBody(12))
                    .foregroundStyle(Color.appDanger)
                    .fixedSize(horizontal: false, vertical: true)
                // 實測前必修第三輪：清除的後果要先講——建立者裝置在遠端開關是關時會把家庭記錄寫成關，之後要再強制開啟
                // 得先在 Console 把 generation 加 1（§7.3「由關轉開一定要換過世代」）。
                Text(Self.clearOverrideReopenNote)
                    .parentFont(.doodleBody(12))
                    .parentInkSoft()
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    showClearOverridePIN = true
                } label: {
                    Text("清除開關覆寫")
                }
                .buttonStyle(.doodle(.ghost))
            }

            if let err = syncService.syncError {
                Text(err)
                    .parentFont(.doodleBody(12))
                    .foregroundStyle(Color.appDanger)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let stateText = memberSyncStateText {
                // 1.17 PR7（§1.2）：成員端七態狀態卡（優先序見 memberSyncStateText）。
                // 開關關閉時所有 1.17 旗標都是初始值 → 這個分支一行都不會執行（鐵則 1）。
                Text(stateText)
                    .parentFont(.doodleBody(12))
                    .parentInkSoft()
                    .fixedSize(horizontal: false, vertical: true)
                if syncService.memberNeedsActivationReview, syncService.memberPausedStarEvents == nil {
                    Button {
                        openActivationReview()
                    } label: {
                        Text("開始檢視")
                    }
                    .buttonStyle(.doodle(.primary))
                }
            } else if showsMemberUploadNote {
                // 1.17：成員寫回被拒是預期中的狀態，中性說明、不是紅字（不承諾之後一定會同步）。
                Text(String(localized: "你是用家庭代碼加入的家長。建立家庭的裝置所做的變更會同步到這台；在這台做的修改目前只保存在這台裝置。"))
                    .parentFont(.doodleBody(12))
                    .parentInkSoft()
                    .fixedSize(horizontal: false, vertical: true)
            }

            if syncService.syncBlockedNeedsUpgrade {
                Label("另一台裝置使用較新版本的點點任務，請先更新 App 才能繼續同步。", systemImage: "exclamationmark.arrow.triangle.2.circlepath")
                    .parentFont(.doodleBody(12))
                    .foregroundStyle(Color.appDanger)
            }

            // 1.17 PR7 驗收必修 6：成員端（過期、被略過、成員記錄寫入錯誤）與建立者端（成員版本比
            // 這台新、容量診斷）的提示。資料來源只有兩條雙向路線會設、回到 1.16 路線時收掉——
            // 開關關閉時 `hasAny` 為假，這一格連間距都不多（鐵則 1）。
            if TwoWaySyncNoticesView.hasAny(syncService) {
                TwoWaySyncNoticesView()
            }
        }
        .settingsCardRow(background: theme.cream)
    }

    /// 1.17 PR7（§1.2）：成員端狀態卡的優先序（SYNC_PR7_DESIGN.md §1.2 的表，1→6）。
    /// 回 nil ＝ 沒有 1.17 狀態要講，維持既有的中性說明（3d55e5b）。
    /// 鐵則 3：延遲照 §3.3 寫「幾分鐘到幾小時」，不寫「即時」。
    private var memberSyncStateText: String? {
        // §7.3「開啟變成關閉」（PR7 驗收必修 6 的 S12）：這台曾以成員身分啟用過、現在開關關了。
        // 放第一順位：關閉期間其他成員狀態（等待允許、已送出…）都停在關閉前的那一刻，已經不成立。
        // 只有 `memberPausedStarEvents` 非 nil 才出現——開關從沒開過的家庭永遠是 nil（鐵則 1）。
        if let onHold = syncService.memberPausedStarEvents {
            // 1.17.1 第二輪（B）：這台自己記的星星不再在關閉那一輪退掉，重新開啟後由 §6.5 的保留事件折回。
            // 審查 P2-2：關閉期間建立家庭的裝置（1.16 行為）若也改了同一位小孩的星星，最後寫入者勝會把本機蓋回家庭資料，
            // 那幾顆就折不回來（1.16 既有限制）——文案不承諾一定補回。
            if syncService.memberPausedKeptStars > 0 {
                return String(localized: "雙向同步暫停中。這台還沒傳回的 \(syncService.memberPausedKeptStars) 顆星星留在這台；如果建立家庭的裝置在這段期間也改了同一位小孩的星星，重新開啟時以家庭資料為準。")
            }
            return onHold > 0
                ? String(localized: "雙向同步暫停中，有 \(onHold) 筆星星變動暫停傳回。")
                : String(localized: "雙向同步暫停中。")
        }
        if syncService.memberSyncHaltedPinMismatch {
            return String(localized: "這個家庭的雲端資料建立者和這台記得的不同，雙向同步已暫停。")
        }
        if syncService.memberWaitingForCreatorUpgrade {
            return String(localized: "建立家庭的那支手機更新到最新版後，才能開始雙向同步；開始前會先請你檢視這段期間的修改。")
        }
        if syncService.memberNeedsActivationReview {
            return String(localized: "這台有修改需要家長檢視後才能開始雙向同步。")
        }
        if syncService.memberRosterStatus == MemberRosterStatus.pending {
            return String(localized: "已把這台的修改送到雲端，等建立家庭的手機上的家長允許後才會開始合併。")
        }
        // 1.17.3（審查 P3-6）：還有被上傳視窗延後的事件——不說「已是最新」，講出還在排隊的筆數。
        if case .submittedWithBacklog(let at, let waiting) = syncService.memberUploadState {
            return TwoWaySyncNoticeText.memberUploadBacklog(waiting: waiting, time: Self.timeText(at))
        }
        if case .submittedWaitingForMerge(let at) = syncService.memberUploadState {
            return String(localized: "已送出，等建立家庭的手機合併（\(Self.timeText(at))）。合併通常在幾分鐘到幾小時內完成。")
        }
        if case .upToDate(let at) = syncService.memberUploadState {
            return String(localized: "這台的修改都已送出，和家庭資料一致（\(Self.timeText(at))）。")
        }
        return nil
    }
}

// MARK: Reward Settings Section

private struct SettingsRewardSection: View {
    let family: Family?
    let children: [UserProfile]
    let allProfiles: [UserProfile]
    @Environment(\.doodleTheme) private var theme
    @Environment(\.modelContext) private var modelContext
    private var syncService: CloudKitSyncService { .shared }

    var body: some View {
        Section {
            if let family {
                VStack(alignment: .leading, spacing: 12) {
                    Toggle(isOn: Binding(
                        get: { family.dailyCompletionBonusEnabled },
                        set: { family.dailyCompletionBonusEnabled = $0 }
                    )) {
                        DoodleSettingsRow(
                            icon: "checkmark.seal.fill",
                            iconFill: theme.gold.opacity(0.7),
                            title: String(localized: "每日完成獎勵")
                        ) {
                            EmptyView()
                        }
                    }
                    .tint(theme.primary)
                    .onChange(of: family.dailyCompletionBonusEnabled) { _, newValue in
                        // Revoke or restore today's bonus for every child so
                        // currentStars is immediately correct in all child views.
                        for child in children {
                            PointsService.revokeOrAdjustTodayBonus(for: child, family: family)
                        }
                        if newValue {
                            // Feature just re-enabled: proactively award the bonus
                            // to any child who completed all tasks today but hadn't
                            // received it yet (e.g., feature was off at approval time).
                            for child in children {
                                _ = PointsService.checkDailyBonus(for: child, family: family)
                            }
                        }
                        // 1.17（§4.2）：這三處都是 for 迴圈，每個小孩各一筆 `bonusset` 事件。
                        // 任何一個小孩寫失敗 → 這次切換整個沒發生：outbox 的事件丟掉、
                        // model 回捲（連 Toggle 的值一起），不存檔也不同步。
                        if StarEventRecorder.shared.transactionFailed {
                            StarEventRecorder.shared.discard()
                            modelContext.rollback()
                            return
                        }
                        do {
                            try modelContext.save()
                            StarEventRecorder.shared.commit()
                        } catch {
                            StarEventRecorder.shared.discard()
                            // 開關關閉時這裡是 1.16 的 `try? modelContext.save()`：
                            // 忽略失敗、Toggle 的值留著、照樣同步。回捲只在有記錄事件時才做。
                            if StarEventRecorder.shared.isRecording {
                                modelContext.rollback()
                                return
                            }
                        }
                        syncService.sync(family: family, profiles: allProfiles, context: modelContext)
                    }

                    if family.dailyCompletionBonusEnabled {
                        DoodleDashedLine()
                        Stepper(value: Binding(
                            get: { family.dailyCompletionBonusStars },
                            set: { family.dailyCompletionBonusStars = $0 }
                        ), in: 1...5) {
                            HStack {
                                Text("額外獎勵星數")
                                    .parentFont(.doodleHandwrite(15))
                                    .parentInk()
                                Spacer()
                                HStack(spacing: 2) {
                                    ForEach(0..<family.dailyCompletionBonusStars, id: \.self) { _ in
                                        Image(systemName: "star.fill")
                                            .font(.caption)
                                            .foregroundStyle(theme.starIcon)
                                    }
                                }
                            }
                        }
                        .onChange(of: family.dailyCompletionBonusStars) { _, _ in
                            // Adjust today's bonus amount for every child.
                            for child in children {
                                PointsService.revokeOrAdjustTodayBonus(for: child, family: family)
                            }
                            // 1.17：同上——Stepper 的值也由 rollback 一起回捲。
                            if StarEventRecorder.shared.transactionFailed {
                                StarEventRecorder.shared.discard()
                                modelContext.rollback()
                                return
                            }
                            do {
                                try modelContext.save()
                                StarEventRecorder.shared.commit()
                            } catch {
                                StarEventRecorder.shared.discard()
                                // 同上：開關關閉時逐行回到 1.16 的 `try? modelContext.save()`。
                                if StarEventRecorder.shared.isRecording {
                                    modelContext.rollback()
                                    return
                                }
                            }
                            syncService.sync(family: family, profiles: allProfiles, context: modelContext)
                        }
                    }
                }
                .settingsCardRow(background: theme.paper)

                // 1.9 約定機制：每日扣星上限（比照每日完成獎勵的 UI 模式）
                VStack(alignment: .leading, spacing: 12) {
                    Toggle(isOn: Binding(
                        get: { family.dailyPenaltyCapEnabled },
                        set: {
                            family.dailyPenaltyCapEnabled = $0
                            family.penaltySettingsUpdatedAt = Date()
                        }
                    )) {
                        DoodleSettingsRow(
                            icon: "hand.raised.fill",
                            iconFill: theme.orange.opacity(0.6),
                            title: String(localized: "每日扣星上限")
                        ) {
                            EmptyView()
                        }
                    }
                    .tint(theme.primary)
                    .onChange(of: family.dailyPenaltyCapEnabled) { _, _ in
                        try? modelContext.save()
                        syncService.sync(family: family, profiles: allProfiles, context: modelContext)
                    }

                    if family.dailyPenaltyCapEnabled {
                        DoodleDashedLine()
                        Stepper(value: Binding(
                            get: { family.dailyPenaltyCap },
                            set: {
                                family.dailyPenaltyCap = $0
                                family.penaltySettingsUpdatedAt = Date()
                            }
                        ), in: 1...10) {
                            HStack {
                                Text("每天最多扣")
                                    .parentFont(.doodleHandwrite(15))
                                    .parentInk()
                                Spacer()
                                HStack(spacing: 3) {
                                    Text("\(family.dailyPenaltyCap)")
                                        .parentFont(.doodleHandwrite(16))
                                        .parentInk()
                                    Image(systemName: "star.fill")
                                        .font(.caption)
                                        .foregroundStyle(theme.starIcon)
                                }
                            }
                        }
                        .onChange(of: family.dailyPenaltyCap) { _, _ in
                            try? modelContext.save()
                            syncService.sync(family: family, profiles: allProfiles, context: modelContext)
                        }
                    }
                }
                .settingsCardRow(background: theme.paper)
            }
        } header: {
            DoodleSectionHeader(text: String(localized: "獎勵設定"))
        } footer: {
            if let family {
                let bonusText = family.dailyCompletionBonusEnabled
                    ? String(localized: "小孩完成當日所有任務後，額外獲得 \(family.dailyCompletionBonusStars) 顆星。")
                    : String(localized: "開啟後，小孩完成當日所有任務可獲得額外星星獎勵。")
                let capText = family.dailyPenaltyCapEnabled
                    ? String(localized: "約定扣星每天全家最多 \(family.dailyPenaltyCap) 顆；達上限後仍可記錄約定與指派補救任務。")
                    : String(localized: "每日扣星上限已關閉——約定扣星不設每日總量限制。")
                DoodleSectionFooter(text: bonusText + "\n" + capText)
            }
        }
    }
}

// MARK: Notification Section

private struct SettingsNotificationSection: View {
    @Binding var notificationsEnabled: Bool
    /// Children's names baked into the reminder copy (S2.2.5).
    let childNames: [String]
    // Persisted (S2.2.5) so the picker reflects the actually-scheduled time
    // across launches, and so the one-day suppression can restore the
    // repeating reminder with the right time.
    @AppStorage(NotificationService.reminderHourKey) private var reminderHour = 16
    @AppStorage(NotificationService.reminderMinuteKey) private var reminderMinute = 0
    @Environment(\.doodleTheme) private var theme

    /// 1.13 (#5/#10)：通知開關的副作用只在使用者親手切換時發生。以前掛在
    /// onChange(of: notificationsEnabled)，checkNotificationStatus 非同步回寫
    /// 的程式性狀態也會觸發：回寫 true 就重排每日提醒，把「今天已抑制、只剩
    /// 明天單次」的提醒換回今天也會響的重複提醒；回寫 false（抑制後的單次已
    /// 被消耗、pending 暫時是空的）就 cancelAllNotifications 順手把
    /// dailyReminderEnabled 關掉，之後 restoreDailyReminderIfNeeded 永遠 guard
    /// 掉。現在程式性回寫直接改 @State、不經過這個 setter，也就沒有副作用。
    private var notificationsToggleBinding: Binding<Bool> {
        Binding(
            get: { notificationsEnabled },
            set: { newValue in
                guard newValue != notificationsEnabled else { return }
                notificationsEnabled = newValue
                userDidToggleNotifications(newValue)
            }
        )
    }

    private func userDidToggleNotifications(_ enabled: Bool) {
        if enabled {
            NotificationService.requestPermission()
            NotificationService.scheduleDailyReminder(
                hour: reminderHour, minute: reminderMinute,
                childNames: childNames
            )
        } else {
            NotificationService.cancelAllNotifications()
        }
    }

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                Toggle(isOn: notificationsToggleBinding) {
                    DoodleSettingsRow(
                        icon: "bell.fill",
                        iconFill: theme.yellow.opacity(0.7),
                        title: String(localized: "每日任務提醒")
                    ) {
                        EmptyView()
                    }
                }
                .tint(theme.primary)

                if notificationsEnabled {
                    DoodleDashedLine()
                    HStack {
                        Text("提醒時間")
                            .parentFont(.doodleHandwrite(15))
                            .parentInk()
                        Spacer()
                        Picker("小時", selection: $reminderHour) {
                            ForEach(6..<22, id: \.self) { h in
                                Text(String(format: "%02d", h)).tag(h)
                            }
                        }
                        .pickerStyle(.menu)
                        .tint(theme.inkSoft)
                        Text(":")
                            .parentFont(.doodleHandwrite(15))
                            .parentInkSoft()
                        Picker("分鐘", selection: $reminderMinute) {
                            ForEach([0, 15, 30, 45], id: \.self) { m in
                                Text(String(format: "%02d", m)).tag(m)
                            }
                        }
                        .pickerStyle(.menu)
                        .tint(theme.inkSoft)
                    }
                    .onChange(of: reminderHour) { _, _ in
                        NotificationService.scheduleDailyReminder(
                            hour: reminderHour, minute: reminderMinute,
                            childNames: childNames
                        )
                    }
                    .onChange(of: reminderMinute) { _, _ in
                        NotificationService.scheduleDailyReminder(
                            hour: reminderHour, minute: reminderMinute,
                            childNames: childNames
                        )
                    }
                }
            }
            .settingsCardRow(background: theme.paper)
        } header: {
            DoodleSectionHeader(text: String(localized: "通知設定"))
        }
    }
}

// MARK: Sync Section

private struct SettingsSyncSection: View {
    let iCloudAvailable: Bool
    let isCheckingSync: Bool
    let lastSyncCheck: Date?
    let syncDiagnostics: CloudKitSharingService.SyncDiagnostics?
    let legacyCleanupError: String?
    let isRetryingLegacyCleanup: Bool
    let legacyWriters: [LegacyOverwriteStore.Writer]
    let familyCode: String
    let effectiveRole: EffectiveFamilyRole
    @Binding var showEnableICloudConfirm: Bool
    @Binding var showICloudRestartAlert: Bool
    @Binding var showTravelShareDetail: Bool
    let onRunSyncCheck: () -> Void
    let onRetryLegacyCleanup: () -> Void
    let onTravelShareToggle: (Bool) -> Void
    let onPresentTravelShareIntro: () -> Void
    @AppStorage(TravelShareSettings.iCloudSyncKey) private var iCloudSyncEnabled = true
    /// 離開家庭時為了保護同 Apple ID 的其他裝置而關掉 iCloud 同步（R3）：iCloud 區塊說明原因。
    @AppStorage(DeviceLocalWipe.iCloudOffNoticeKey) private var iCloudOffAfterLeaving = false
    // 1.16 旅行回憶家庭共享（PR2-U）：兩個子開關走契約的 UserDefaults key
    //（TravelShareSettings；缺值＝開／只 Wi-Fi），「共享狀態」列 push 詳情頁。
    @AppStorage(TravelShareSettings.enabledKey) private var travelShareEnabled = true
    @AppStorage(TravelShareSettings.allowsCellularKey) private var travelShareAllowsCellular = false
    /// 說明卡旗標（決策 (a)）：確認前「共享狀態」列點下去先彈說明卡，不 push 詳情頁。
    @AppStorage(TravelShareSettings.introShownKey) private var travelShareIntroShown = false
    @Environment(\.doodleTheme) private var theme
    private var syncService: CloudKitSyncService { .shared }

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                Toggle(isOn: iCloudSyncToggleBinding) {
                    DoodleSettingsRow(
                        icon: "icloud.fill",
                        iconFill: theme.blue.opacity(0.55),
                        title: String(localized: "啟用 iCloud 同步")
                    ) {
                        EmptyView()
                    }
                }
                .tint(theme.primary)
                .onChange(of: iCloudSyncEnabled) { _, enabled in
                    // 打開要先經過確認框：等它收起來再跳「需要重新啟動」（兩個 alert 接連出現時
                    // SwiftUI 會吞掉後一個）。
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { showICloudRestartAlert = true }
                    // 1.16（R3）：使用者自己重新打開同步 → 「為何被關掉」的說明功成身退。之後使用者
                    // 若再親手關掉，就是真的「只存本機」（家庭快照同步也停，FamilySyncGate）。
                    if enabled { iCloudOffAfterLeaving = false }
                    // 1.16：主開關是旅行共享的前提——關掉時引擎那輪會在守門處撥到
                    // disabled（不碰雲端）；打開則照常跑一輪。
                    Task { await TravelShareEngine.shared.syncNow(reason: .settingsChanged) }
                }

                DoodleDashedLine()

                HStack {
                    Text("iCloud 帳號狀態")
                        .parentFont(.doodleHandwrite(15))
                        .parentInk()
                    Spacer()
                    HStack(spacing: 6) {
                        // 1.17 第 5 批：B／C 用字色版綠／橘、沒有墨框（見 StyleComponents）。
                        DoodleStatusDot(isOK: iCloudAvailable)
                        Text(iCloudAvailable ? String(localized: "已登入") : String(localized: "未登入"))
                            .parentFont(.doodleBody(14))
                            .parentInkSoft()
                    }
                }
            }
            .settingsCardRow(background: theme.paper)
            .id("settingsSync")

            travelShareCard
            travelShareStatusRow
                .id("settingsTravelShare")

            // PR7 §2：四種確認卡在設定頁同步區可重入（總覽關掉 App 再進來也找得到）。
            // 開關關閉時 hasAnyCard 的每個資料來源都是初始值 → 這一列一行都不長（鐵則 1）。
            if SyncConfirmationCardsView.hasAnyCard(service: syncService, code: familyCode) {
                SyncConfirmationCardsView()
                    .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 4, trailing: 20))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }

            // 1.17 PR7 驗收必修 6（§4.7 最後一條）：建立者裝置列出最近 30 天寫過這個家庭的舊版裝置
            // ＋最後寫入時間＋「請把家裡所有裝置更新到最新版」。資料只有建立者路線會寫；開關關閉時
            // `twoWaySyncRoute` 永遠 nil，這一列一行都不長（鐵則 1）。
            if syncService.twoWaySyncRoute == .creator, !legacyWriters.isEmpty {
                LegacyWritersCard(writers: legacyWriters)
                    .settingsCardRow(background: theme.cream)
                    .id("settingsLegacyWriters")
            }

            Button {
                onRunSyncCheck()
            } label: {
                DoodleSettingsRow(
                    icon: "arrow.triangle.2.circlepath.icloud",
                    iconFill: theme.blue.opacity(0.55),
                    title: isCheckingSync ? String(localized: "檢查中…") : String(localized: "立即同步並檢查狀態")
                ) {
                    if isCheckingSync {
                        ProgressView().controlSize(.small).tint(theme.inkSoft)
                    } else {
                        SettingsRowChevron()
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isCheckingSync || !iCloudSyncEnabled)
            .settingsCardRow(background: theme.paper)

            SettingsSyncDiagnosticsCard(
                lastSyncCheck: lastSyncCheck,
                syncDiagnostics: syncDiagnostics,
                legacyCleanupError: legacyCleanupError,
                isRetryingLegacyCleanup: isRetryingLegacyCleanup,
                onRetryLegacyCleanup: onRetryLegacyCleanup,
                iCloudSyncEnabled: iCloudSyncEnabled,
                travelShareEnabled: travelShareEnabled,
                familyCode: familyCode
            )
        } header: {
            DoodleSectionHeader(text: String(localized: "iCloud 同步"))
        } footer: {
            DoodleSectionFooter(text: syncSectionFooterText)
        }
    }

    /// 關 → 開要先確認（`showEnableICloudConfirm`）；開 → 關照舊直接生效。
    private var iCloudSyncToggleBinding: Binding<Bool> {
        Binding(
            get: { iCloudSyncEnabled },
            set: { newValue in
                if newValue && !iCloudSyncEnabled {
                    showEnableICloudConfirm = true
                } else {
                    iCloudSyncEnabled = newValue
                }
            }
        )
    }

    private var syncSectionFooterText: String {
        if iCloudSyncEnabled {
            return String(localized: "資料會自動透過 iCloud 在你的所有裝置間同步。停用後需重啟 App 才能生效。")
        }
        if iCloudOffAfterLeaving {
            // 1.16（R3）：說明為什麼被關掉，以及重新打開會發生什麼。第四輪審查：家庭代碼的同步照常
            // （FamilySyncGate），不需要為了和家人同步而打開。
            return String(localized: "離開家庭或清除資料時已關閉這台的 iCloud 同步，避免影響使用同一個 Apple ID 的其他裝置。家庭代碼的同步不受影響，這台照常和其他家人同步，只是這台的資料不會同步到使用同一個 Apple ID 的其他裝置。重新打開 iCloud 同步後，這個 Apple ID 在 iCloud 上原本的資料（可能包含原本家庭的資料）會回到這台。")
        }
        return String(localized: "iCloud 同步已停用，資料僅儲存於本機。重新啟用後需重啟 App 才能生效。")
    }


    // MARK: 旅行回憶家庭共享（1.16 PR2-U）

    /// 子開關卡：「旅行回憶家庭共享」（只在 iCloud 同步開啟時可用）＋
    /// 「使用行動網路下載照片」（預設只 Wi-Fi）。
    private var travelShareCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle(isOn: $travelShareEnabled) {
                DoodleSettingsRow(
                    icon: "airplane.departure",
                    iconFill: theme.green.opacity(0.6),
                    title: String(localized: "旅行回憶家庭共享"),
                    subtitle: String(localized: "照片存在建立共享那位家長的 iCloud")
                ) {
                    EmptyView()
                }
            }
            .tint(theme.primary)
            .disabled(!iCloudSyncEnabled)
            .onChange(of: travelShareEnabled) { _, enabled in
                onTravelShareToggle(enabled)
            }

            DoodleDashedLine()

            Toggle(isOn: $travelShareAllowsCellular) {
                DoodleSettingsRow(
                    icon: "antenna.radiowaves.left.and.right",
                    iconFill: theme.orange.opacity(0.55),
                    title: String(localized: "使用行動網路下載照片"),
                    subtitle: String(localized: "關閉時只在 Wi-Fi 下載另一位家長的照片")
                ) {
                    EmptyView()
                }
            }
            .tint(theme.primary)
            .disabled(!iCloudSyncEnabled || !travelShareEnabled)
            .onChange(of: travelShareAllowsCellular) { _, _ in
                Task { await TravelShareEngine.shared.syncNow(reason: .settingsChanged) }
            }

            DoodleDashedLine()

            // 開關語意：關掉只停這台裝置的同步，不撤回共享、不刪對方看得到的照片。
            // 1.16 家庭刪除修正：清掉雲端照片的指引依角色而不同（member 刪不到共享區域）。
            Text(SettingsView.travelShareFooter(for: effectiveRole))
                .parentFont(.doodleBody(12))
                .parentInkSoft(0.8)
                .fixedSize(horizontal: false, vertical: true)
        }
        // 1.17：iCloud 關閉時整張卡 55% 半透明只留給經典簡約；B／C 由停用的列
        // （DoodleSettingsRow）自己換實色淡底＋次要字（§5.2）。
        .classicDisabledOpacity(!iCloudSyncEnabled, 0.55)
        .settingsCardRow(background: theme.paper)
    }

    /// 「共享狀態」列：角色・參與者 N 位・最後同步時間 → 詳情頁。
    /// 說明卡還沒確認（決策 (a)：引擎不會跑）：副標寫「等待你確認共享說明」，點下去
    /// 先彈說明卡（算完 N／X MB）而不是 push 詳情頁。
    private var travelShareStatusRow: some View {
        let status = TravelShareStatus.shared
        let featureOn = iCloudSyncEnabled && travelShareEnabled
        let needsIntro = featureOn && !travelShareIntroShown
        let subtitle: String
        if !featureOn {
            subtitle = String(localized: "同步已停用")
        } else if needsIntro {
            subtitle = TravelShareUIText.waitingForIntroText
        } else {
            subtitle = [TravelShareUIText.roleText(status.role),
                        TravelShareUIText.participantCountText(status.participantCount),
                        TravelShareUIText.lastSyncText(status.lastSyncAt)]
                .joined(separator: String(localized: "・"))   // en 是 " · "
        }
        return Button {
            if needsIntro {
                onPresentTravelShareIntro()
            } else {
                showTravelShareDetail = true
            }
        } label: {
            DoodleSettingsRow(
                icon: "person.2.fill",
                iconFill: theme.blue.opacity(0.55),
                title: String(localized: "共享狀態"),
                subtitle: subtitle
            ) {
                HStack(spacing: 6) {
                    if case .syncing = status.phase, featureOn {
                        ProgressView().controlSize(.small).tint(theme.inkSoft)
                            .accessibilityLabel(Text("同步中"))
                    } else if case .error = status.phase, featureOn {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(Color.appDanger)
                            .accessibilityLabel(Text("同步發生問題"))
                    } else if status.phase == .waitingForOwner, featureOn {
                        Image(systemName: "hourglass")
                            .parentInkSoft(0.7)
                            .accessibilityLabel(Text("等待建立者"))
                    }
                    SettingsRowChevron()
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .settingsCardRow(background: theme.paper)
        .id("settingsTravelShare")
    }
}

// MARK: Sync diagnostics

/// A separate View keeps diagnostic layout out of SettingsSyncSection's concrete
/// body type. Only technical details collapse; failures and recovery stay visible.
private struct SettingsSyncDiagnosticsCard: View {
    let lastSyncCheck: Date?
    let syncDiagnostics: CloudKitSharingService.SyncDiagnostics?
    let legacyCleanupError: String?
    let isRetryingLegacyCleanup: Bool
    let onRetryLegacyCleanup: () -> Void
    let iCloudSyncEnabled: Bool
    let travelShareEnabled: Bool
    let familyCode: String
    @State private var diagnosticsExpanded = false
    @Environment(\.doodleTheme) private var theme

    @ViewBuilder
    var body: some View {
        let storeStatus = UserDefaults.standard.string(forKey: KidHabitTrackerApp.cloudKitStatusKey)
        let cloudKitError = UserDefaults.standard.string(forKey: KidHabitTrackerApp.cloudKitInitErrorKey)
        let localStoreError = UserDefaults.standard.string(forKey: KidHabitTrackerApp.localStoreInitErrorKey)
        let initError = cloudKitError ?? localStoreError
        if lastSyncCheck != nil || syncDiagnostics != nil || storeStatus != nil || initError != nil
            || legacyCleanupError != nil {
            VStack(alignment: .leading, spacing: 8) {
                if let lastSyncCheck {
                    HStack {
                        Text("上次檢查")
                            .parentFont(.doodleBody(12))
                            .parentInkSoft()
                        Spacer()
                        Text(lastSyncCheck.formatted(date: .abbreviated, time: .shortened))
                            .parentFont(.doodleBody(12))
                            .parentInkSoft()
                    }
                }

                // The Dashboard fallback banner links here. Keep the consequence
                // visible without requiring the user to open technical diagnostics.
                SettingsSyncDiagnosticWarning(
                    hasCloudKitError: cloudKitError != nil,
                    hasLocalStoreError: localStoreError != nil,
                    storeStatus: storeStatus,
                    diagnostics: syncDiagnostics
                )
                legacyTravelCleanupBlock

                DisclosureGroup(isExpanded: $diagnosticsExpanded) {
                    SettingsSyncTechnicalDetails(
                        syncDiagnostics: syncDiagnostics,
                        storeStatus: storeStatus,
                        initError: initError,
                        iCloudSyncEnabled: iCloudSyncEnabled,
                        travelShareEnabled: travelShareEnabled,
                        familyCode: familyCode
                    )
                    .padding(.top, 8)
                } label: {
                    Text("同步診斷")
                        .parentFont(.doodleHandwrite(15))
                        .parentInk()
                }
                .tint(theme.inkSoft)
                .accessibilityIdentifier("settingsSyncDiagnostics")
            }
            .settingsCardRow(background: theme.cream)
        }
    }

    /// 1.16 搬遷 PR：主 store 的 1.15 舊旅行列刪不掉時才出現。連續失敗
    /// `LegacyTravelMigration.maxCleanupAttempts` 次後自動重試會停掉，只剩這顆按鈕。
    @ViewBuilder
    private var legacyTravelCleanupBlock: some View {
        if let legacyCleanupError {
            VStack(alignment: .leading, spacing: 4) {
                DoodleDashedLine()
                    .padding(.vertical, 2)
                Text("舊版旅行資料清理未完成：\(legacyCleanupError)")
                    .parentFont(.doodleBody(11))
                    .foregroundStyle(Color.appDanger)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    onRetryLegacyCleanup()
                } label: {
                    Text(isRetryingLegacyCleanup ? "清理中…" : "重試清理")
                        .parentFont(.doodleBody(12))
                        .foregroundStyle(theme.blueText)
                }
                .buttonStyle(.plain)
                .disabled(isRetryingLegacyCleanup)
            }
        }
    }

}

/// Plain-language warning is independent of disclosure state. No raw error or
/// CloudKit schema instructions appear here; those remain in technical details.
private struct SettingsSyncDiagnosticWarning: View {
    let hasCloudKitError: Bool
    let hasLocalStoreError: Bool
    let storeStatus: String?
    let diagnostics: CloudKitSharingService.SyncDiagnostics?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if hasCloudKitError {
                Text("iCloud 同步未啟用")
                    .parentFont(.doodleHandwrite(15))
                    .foregroundStyle(Color.appDanger)
                Text("這台的 iCloud 備份暫時無法使用，資料仍保存在本機。")
                    .parentFont(.doodleBody(12))
                    .parentInkSoft()
                    .fixedSize(horizontal: false, vertical: true)
            } else if hasLocalStoreError, let storeStatus {
                // Includes the existing warning that travel data will not be
                // saved this launch; hiding it would conceal potential data loss.
                Text(storeStatus)
                    .parentFont(.doodleBody(12))
                    .foregroundStyle(Color.appDanger)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let diagnostics, !diagnostics.zoneExists {
                Label("同步發生問題", systemImage: "exclamationmark.triangle.fill")
                    .parentFont(.doodleHandwrite(15))
                    .foregroundStyle(Color.appSecondary)
                Text("請檢查網路連線，並確認 iCloud 已在系統設定中登入。")
                    .parentFont(.doodleBody(12))
                    .parentInkSoft()
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct SettingsSyncTechnicalDetails: View {
    let syncDiagnostics: CloudKitSharingService.SyncDiagnostics?
    let storeStatus: String?
    let initError: String?
    let iCloudSyncEnabled: Bool
    let travelShareEnabled: Bool
    let familyCode: String
    /// 1.17.4 L1 診斷列（只讀）：所有 Family 列，用來數重複的家庭資料與小孩。
    @Query private var families: [Family]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let diag = syncDiagnostics {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Image(systemName: diag.zoneExists ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(diag.zoneExists ? Color.appSuccess : Color.appSecondary)
                        Text(diag.summary)
                            .parentFont(.doodleHandwrite(15))
                            .parentInk()
                    }
                    if let hint = diag.hint {
                        Text(hint)
                            .parentFont(.doodleBody(12))
                            .parentInkSoft()
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            // Technical store status stays available when diagnostics are expanded.
            if let storeStatus {
                Text("本機儲存：\(storeStatus)")
                    .parentFont(.doodleBody(11))
                    .parentInkSoft(0.8)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // 1.17.4 L1：這台有幾份家庭資料、哪些小孩有重複（同 id／同名不同 id）。只讀不寫。
            Text(DuplicateDiagnostics.displayLine(DuplicateDiagnostics.summary(families: families)))
                .parentFont(.doodleBody(11))
                .parentInkSoft(0.8)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("settingsDuplicateDiagnostics")
            if let initError {
                Text("錯誤詳情：\(initError)")
                    .parentFont(.doodleBody(11))
                    .foregroundStyle(Color.appDanger)
                    .fixedSize(horizontal: false, vertical: true)
            }

            travelShareDiagnosticsBlock
        }
    }

    /// 1.16 旅行共享診斷（角色／共享區域／參與者數／最後一輪）：只讀
    /// TravelShareStatus.shared，不碰引擎內部。
    private var travelShareDiagnosticsBlock: some View {
        let status = TravelShareStatus.shared
        let featureOn = iCloudSyncEnabled && travelShareEnabled
        return VStack(alignment: .leading, spacing: 3) {
            DoodleDashedLine()
                .padding(.vertical, 2)
            Text("旅行共享")
                .parentFont(.doodleBody(12))
                .parentInkSoft()
            Text("角色：\(featureOn ? TravelShareUIText.roleText(status.role) : TravelShareUIText.diagnosticsPhaseText(.disabled))")
                .parentFont(.doodleBody(11))
                .parentInkSoft(0.8)
            Text("共享區域：\(TravelShareUIText.zoneText(role: status.role, familyCode: familyCode))")
                .parentFont(.doodleBody(11))
                .parentInkSoft(0.8)
                .fixedSize(horizontal: false, vertical: true)
            Text("參與者：\(status.participantCount) 位")
                .parentFont(.doodleBody(11))
                .parentInkSoft(0.8)
            Text("最後一輪：\(status.lastSyncAt.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? String(localized: "尚未同步"))・\(TravelShareUIText.diagnosticsPhaseText(featureOn ? status.phase : .disabled))")
                .parentFont(.doodleBody(11))
                .parentInkSoft(0.8)
                .fixedSize(horizontal: false, vertical: true)
            if status.pendingUploadCount + status.pendingDownloadCount > 0 {
                Text("待上傳 \(status.pendingUploadCount)・待下載 \(status.pendingDownloadCount)")
                    .parentFont(.doodleBody(11))
                    .parentInkSoft(0.8)
            }
        }
    }
}

// MARK: Data Section

private struct SettingsDataSection: View {
    let importError: String?
    let preActivationBackups: [PreActivationBackupEntry]
    @Binding var showImporter: Bool
    @Binding var showDiaryExport: Bool
    @Binding var showArchivedItems: Bool
    @Binding var showPreActivationBackups: Bool
    let onExport: () -> Void
    let onRestoreDefaults: () -> Void
    @Environment(\.doodleTheme) private var theme

    // 內容放在 `dataSection`：名稱與 1.17.0 (1) 相同（TwoWaySyncScreenWiringTests 釘這一段）。
    var body: some View { dataSection }

    private var dataSection: some View {
        Section {
            Button {
                onExport()
            } label: {
                DoodleSettingsRow(
                    icon: "square.and.arrow.up",
                    iconFill: theme.green.opacity(0.6),
                    title: String(localized: "匯出家庭資料")
                ) {
                    SettingsRowChevron()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .settingsCardRow(background: theme.paper)
            .id("settingsData")

            Button {
                showImporter = true
            } label: {
                DoodleSettingsRow(
                    icon: "square.and.arrow.down",
                    iconFill: theme.green.opacity(0.6),
                    title: String(localized: "匯入家庭資料")
                ) {
                    SettingsRowChevron()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .settingsCardRow(background: theme.paper)

            if let importError {
                Text(importError)
                    .parentFont(.doodleBody(13))
                    .parentInk()
                    .fixedSize(horizontal: false, vertical: true)
                    .settingsCardRow(background: theme.red)
            }

            // 1.17 PR7 驗收必修 4（§6.2 第 1 步「設定頁可以分享這個檔案」）：§6 啟用前自動存的備份。
            // 檔案只在成員這台真的啟用過雙向同步才存在——開關從沒開過的家庭一份都沒有，這一列不長。
            if !preActivationBackups.isEmpty {
                preActivationBackupsRow
            }

            // 1.11 匯出批：小孩日記備份（zip＝離線 HTML 相簿＋原聲＋照片）。
            Button {
                showDiaryExport = true
            } label: {
                DoodleSettingsRow(
                    icon: "book.closed.fill",
                    iconFill: theme.blue.opacity(0.6),
                    title: String(localized: "日記備份")
                ) {
                    SettingsRowChevron()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .settingsCardRow(background: theme.paper)

            Button {
                onRestoreDefaults()
            } label: {
                DoodleSettingsRow(
                    icon: "arrow.counterclockwise.circle",
                    iconFill: theme.orange.opacity(0.55),
                    title: String(localized: "恢復預設任務範本與獎勵")
                ) {
                    SettingsRowChevron()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .settingsCardRow(background: theme.paper)

            // S2.2.3: retired (isActive == false) templates/rewards live on
            // for history — this page lets parents un-archive them singly.
            Button {
                showArchivedItems = true
            } label: {
                DoodleSettingsRow(
                    icon: "archivebox",
                    iconFill: theme.orange.opacity(0.55),
                    title: String(localized: "已封存的任務與獎勵")
                ) {
                    SettingsRowChevron()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .settingsCardRow(background: theme.paper)
        } header: {
            DoodleSectionHeader(text: String(localized: "資料管理"))
        } footer: {
            DoodleSectionFooter(text: String(localized: "匯出：將完整家庭資料存為 JSON 檔，可透過 AirDrop 或訊息傳給另一位家長。\n匯入：將另一位家長的匯出檔與現有資料合併，較新的變更會被保留，不會整批覆蓋。\n恢復預設：把誤刪的內建任務範本與獎勵補回來，已有的項目不會重複。"))
        }
    }

    /// §6 的「移除前會自動存一份備份檔，可以在『設定 → 資料管理 → 雙向同步前的備份』找到」
    /// 指的就是這一列（`MemberActivationView.backupHint`；標題共用 `PreActivationBackupsView.title`）。
    private var preActivationBackupsRow: some View {
        Button {
            showPreActivationBackups = true
        } label: {
            DoodleSettingsRow(
                icon: "externaldrive.fill.badge.timemachine",
                iconFill: theme.green.opacity(0.6),
                title: PreActivationBackupsView.title,
                subtitle: String(localized: "\(preActivationBackups.count) 份")
            ) {
                SettingsRowChevron()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .settingsCardRow(background: theme.paper)
    }
}

// MARK: About / Legal Section

private struct SettingsAboutSection: View {
    let deletionOptions: FamilyDeletionOptions
    let effectiveRole: EffectiveFamilyRole
    let hasFamilyCodeForDeletion: Bool
    let isDeletingAll: Bool
    let isPreparingDeviceClear: Bool
    @Binding var activeSheet: ActiveSheet?
    @Binding var showSyncLabPIN: Bool
    let onBeginDeletion: (FamilyDeletionAction) -> Void
    // §7.3 隱藏選單（PR7 §4）：版本列連點計數。
    @State private var syncLabTapCount = 0
    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var parentStyle
    private var syncService: CloudKitSyncService { .shared }

    var body: some View {
        Section {
            Link(destination: SettingsView.privacyPolicyURL) {
                DoodleSettingsRow(
                    icon: "hand.raised.fill",
                    iconFill: theme.purple.opacity(0.55),
                    title: String(localized: "隱私權政策")
                ) {
                    Image(systemName: "arrow.up.right.square")
                        .font(.caption.weight(.bold))
                        .parentInkSoft(0.7)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .settingsCardRow(background: theme.paper)

            Button {
                activeSheet = .termsOfUse
            } label: {
                DoodleSettingsRow(
                    icon: "doc.text.fill",
                    iconFill: theme.purple.opacity(0.55),
                    title: String(localized: "使用條款")
                ) {
                    SettingsRowChevron()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .settingsCardRow(background: theme.paper)

            Button {
                activeSheet = .fontsLicense
            } label: {
                DoodleSettingsRow(
                    icon: "textformat",
                    iconFill: theme.purple.opacity(0.55),
                    title: String(localized: "字型授權")
                ) {
                    SettingsRowChevron()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .settingsCardRow(background: theme.paper)

            DoodleSettingsRow(
                icon: "app.badge",
                title: String(localized: "版本")
            ) {
                Text(appVersion)
                    .parentFont(.doodleBody(14))
                    .parentInkSoft()
            }
            .settingsCardRow(background: theme.paper)
            .contentShape(Rectangle())
            .onTapGesture {
                // §7.3 隱藏選單入口（SYNC_PR7_DESIGN.md §4）：版本列連點 7 次。
                // 連點後才做環境＋允許名單檢查（絕不在同步路徑上）；不過就什麼都不
                // 發生——App Store 使用者連點只是點了版本號。
                syncLabTapCount += 1
                guard syncLabTapCount >= 7 else { return }
                syncLabTapCount = 0
                Task {
                    if await syncService.syncLabAvailable() {
                        showSyncLabPIN = true
                    }
                }
            }

            // 1.16 家庭刪除修正（R2）：依角色顯示刪除入口，兩個動作分開、各自說明範圍。
            familyDeletionRows
        } header: {
            DoodleSectionHeader(text: String(localized: "關於與隱私"))
        } footer: {
            DoodleSectionFooter(text: SettingsView.deletionFooter(for: effectiveRole, hasFamilyCode: hasFamilyCodeForDeletion))
        }
    }

    // MARK: Family deletion rows（1.16 FAMILY_DELETE_1.16_SPEC R1／R2）

    @ViewBuilder
    private var familyDeletionRows: some View {
        let options = deletionOptions
        familyDeletionRow(options.primary, isPrimary: true)
            .id(options.secondary == nil ? "settingsBottom" : "settingsDeletePrimary")
        if let secondary = options.secondary {
            familyDeletionRow(secondary, isPrimary: false)
                .id("settingsBottom")
        }
    }

    /// 文案函式仍在 `SettingsView`（測試呼叫 `SettingsView.deletionTitle`）；這裡只是轉呼叫，
    /// 讓下面那一列的字面和 1.16 起的原始碼釘點（SyncSafetyReviewTests.testCopyFixes）一字不差。
    private static func deletionTitle(for action: FamilyDeletionAction, role: EffectiveFamilyRole,
                                      hasFamilyCode: Bool) -> String {
        SettingsView.deletionTitle(for: action, role: role, hasFamilyCode: hasFamilyCode)
    }

    /// 主要動作維持 appDanger 紅卡（pastel red card, ink text）；次要動作是一般紙卡。
    private func familyDeletionRow(_ action: FamilyDeletionAction, isPrimary: Bool) -> some View {
        Button {
            onBeginDeletion(action)
        } label: {
            DoodleSettingsRow(
                icon: SettingsView.deletionIcon(for: action),
                iconFill: isPrimary
                    ? (parentStyle == .classic ? Color.appDangerFill.opacity(0.35) : .white.opacity(0.75))
                    : theme.red.opacity(0.35),
                title: Self.deletionTitle(for: action, role: effectiveRole, hasFamilyCode: hasFamilyCodeForDeletion),
                subtitle: SettingsView.deletionSubtitle(for: action),
                isDestructive: true
            ) {
                if isPreparingDeviceClear && action != .deleteWholeFamily {
                    ProgressView().controlSize(.small).tint(theme.inkSoft)
                } else {
                    SettingsRowChevron()
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDeletingAll || isPreparingDeviceClear)
        .settingsCardRow(background: isPrimary ? Color.appDangerFill : theme.paper)
    }

    private var appVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(version) (\(build))"
    }
}

// MARK: Sheet content

/// `SettingsView` 的 `.sheet(item:)` 內容（原本是 body 內的 switch）。
private struct SettingsSheetContent: View {
    let sheet: ActiveSheet
    let family: Family?
    let familyCode: String
    let isVerifiedCreator: Bool
    let twoWaySyncActive: Bool
    @Binding var activeSheet: ActiveSheet?
    let onSaved: () -> Void
    let onContinueDeletion: (FamilyDeletionAction) -> Void
    let onDeleteAllData: () -> Void
    @AppStorage(TravelShareSettings.enabledKey) private var travelShareEnabled = true

    var body: some View {
        switch sheet {
        case .changePIN:
            if let family { ChangePINView(family: family) }
        case .forcedSetPIN:
            if let family {
                ChangePINView(family: family, isForcedSetup: true) {
                    // B5: PIN set — retire the persistent post-join flag
                    // (same semantics as the onboarding join path).
                    UserDefaults.standard.removeObject(forKey: "needsPINSetupAfterJoin")
                }
            }
        // 1.13 (#6)：四條編輯路徑儲存成功後立即推送同步（onSaved）。
        case .addChild:
            if let family { AddChildView(family: family, onSaved: onSaved) }
        case .editChild(let child):
            EditChildView(child: child, onSaved: onSaved)
        case .editParent(let parent):
            EditParentView(parent: parent, onSaved: onSaved)
        case .editLevel(let level):
            EditLevelView(level: level, onSaved: onSaved)
        case .termsOfUse:
            TermsOfUseView()
        case .fontsLicense:
            FontsLicenseView()
        case .verifyDeletePIN(let action):
            if let family {
                VerifyDeletePINView(family: family, prompt: SettingsView.pinPrompt(for: action)) {
                    // Defer the next sheet/alert past the sheet dismissal
                    // animation so SwiftUI doesn't swallow the presentation
                    // change during the transition.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        onContinueDeletion(action)
                    }
                }
            }
        case .deleteWholeFamily:
            DeleteWholeFamilySheet(
                familyCode: familyCode,
                isVerifiedCreator: isVerifiedCreator,
                twoWaySyncActive: twoWaySyncActive
            ) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    onDeleteAllData()
                }
            }
        case .travelShareIntro(let photoCount, let megabytes):
            // 1.16：開關第一次打開的一次性說明卡。「開始共享」保持開、觸發
            // 引擎（setEnabled(true) 內部已跑一輪，不再多叫 syncNow）；「先不要」
            // 把開關關回去。兩者都記錄已顯示。
            TravelShareIntroSheet(photoCount: photoCount, megabytes: megabytes) {
                TravelShareIntro.hasShown = true
                activeSheet = nil
                travelShareEnabled = true
                Task { await TravelShareEngine.shared.setEnabled(true) }
            } onLater: {
                TravelShareIntro.hasShown = true
                activeSheet = nil
                travelShareEnabled = false
            }
        }
    }
}
