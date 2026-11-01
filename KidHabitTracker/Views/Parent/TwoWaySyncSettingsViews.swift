import SwiftData
import SwiftUI

// MARK: - 1.17 PR7 驗收：設定頁的雙向同步接線（必修 3／4／6）
//
// 前幾個 PR 把服務層狀態做好了、畫面的呼叫點卻是 0（PR7_VERDICT 必修 3、4、6）。這一個檔案收
// 設定頁要用的幾塊畫面，SettingsView 只負責「在哪裡、什麼條件下」把它們放上去：
//
//   * `MemberNicknameRow`：成員自己取暱稱（§2.4）——核准卡、「由 X 發起」、刪除橫幅都靠它。
//   * `CreatorDeviceNameRow`：建立者替這台取名（實測前必修 B）——「最近刪除」的「完整資料存在『X』」靠它。
//   * `TwoWaySyncNoticesView`：成員端過期／被略過提示、成員記錄寫入錯誤的說明（§3.1、§4.4、§4.6），
//     建立者端「成員版本比這台新」與容量診斷（§3.2 (b)、§2.3）。
//   * `LegacyWritersCard`：最近 30 天寫過這個家庭的舊版裝置（§4.7 最後一條）。
//   * `PreActivationBackupsView`：§6 啟用前自動存下的備份檔（§6.2 第 1 步「設定頁可以分享」）。
//
// **開關關閉時全部看不到**：前三個的資料來源只有成員／建立者路線會寫（回到 1.16 路線時
// `CloudKitSyncService.clearTwoWayRouteStatus` 收掉），入口條件在 SettingsView 用
// `twoWaySyncRoute` 守；備份檔只有在 §6 真的啟用過才存在（開關從沒開過的家庭一個都沒有）。

/// §2.4 成員暱稱的共用文案（設定頁列與 §6 檢視畫面兩處用同一句說明）。
enum MemberNicknameText {
    static var title: String { String(localized: "這台的暱稱") }
    static var sectionTitle: String { String(localized: "給這台取個暱稱") }
    /// 照規格寫：不自動帶入裝置名稱或 Apple ID 名稱。
    static var explanation: String {
        String(localized: "建立家庭的手機上的家長會用這個名字認出這台，例如「媽媽的 iPhone」。不會自動帶入裝置名稱或 Apple ID 名稱。")
    }
    static var placeholder: String { String(localized: "例如：媽媽的 iPhone") }
}

// MARK: - 必修 3：這台的暱稱

/// 設定頁「家長帳號共享」區、**成員路線才出現**的「這台的暱稱」列（PR7 驗收必修 3；規格 §2.4）。
///
/// 點下去是一個輸入框（預設是目前存的暱稱，**沒有就空白**——不拿裝置名稱或 Apple ID 名稱來填）。
/// 存好之後呼叫 `onSaved`（設定頁接著同步一輪）：`MemberRecordPlanner.unchanged` 有比 label，
/// 下一輪成員同步就會重寫記錄，建立者的名單在讀到那一版時更新。暱稱不是家庭資料（不改任何
/// 小孩、任務、星星），所以不另外要 PIN——這一頁本來就在家長區。
struct MemberNicknameRow: View {
    let code: String
    var onSaved: () -> Void = {}

    @Environment(\.doodleTheme) private var theme
    @State private var stored: String?
    @State private var draft = ""
    @State private var isEditing = false

    var body: some View {
        Button {
            draft = stored ?? ""
            isEditing = true
        } label: {
            DoodleSettingsRow(
                icon: "tag.fill",
                iconFill: theme.blue.opacity(0.55),
                title: MemberNicknameText.title,
                subtitle: stored ?? String(localized: "未設定")
            ) {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
                    .parentInkSoft(0.7)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onAppear { stored = MemberRecordLabel.stored(code: code) }
        .alert(MemberNicknameText.title, isPresented: $isEditing) {
            TextField(MemberNicknameText.placeholder, text: $draft)
            Button("取消", role: .cancel) {}
            Button("儲存") { save() }
        } message: {
            Text(MemberNicknameText.explanation)
        }
    }

    private func save() {
        let before = MemberRecordLabel.stored(code: code)
        MemberRecordLabel.set(draft, code: code)
        stored = MemberRecordLabel.stored(code: code)
        if stored != before { onSaved() }
    }
}

// MARK: - 實測前必修 B：這台裝置的名稱（建立者路線）

/// 建立者替這台取名的共用文案（設定頁列與「最近刪除」頁尾的路徑用同一組字串）。
enum CreatorDeviceNameText {
    static var title: String { String(localized: "這台裝置的名稱") }
    /// 照實寫：寫進之後的刪除紀錄、存放在雲端；不自動帶入裝置名稱或 Apple ID 名稱。
    static var explanation: String {
        String(localized: "同一個 Apple ID 的其他裝置會在「最近刪除」用這個名字，告訴你完整資料存在哪一台。名字會寫進之後的刪除紀錄、存放在雲端；不會自動帶入裝置名稱或 Apple ID 名稱。")
    }
    static var placeholder: String { String(localized: "例如：爸爸的 iPad") }
    /// 「最近刪除」頁尾：到哪裡取名（路徑＝設定頁實際的區塊與列，同一組字串）。
    static var recentDeletionsHint: String {
        String(localized: "在建立家庭的 Apple ID 上的每台裝置，到「設定 → 家長帳號共享 → 這台裝置的名稱」取個名字，之後的刪除紀錄就會寫明完整資料存在哪一台。")
    }
}

/// 設定頁「家長帳號共享」區、**建立者路線才出現**的「這台裝置的名稱」列（實測前必修 B）。
///
/// 這台偵測到成員的刪除、存 vault 時，把這個名字寫進刪除摘要（`vaultDeviceName`），同一個 Apple ID 的
/// 其他裝置在「最近刪除」才講得出「完整資料存在『X』」。比照成員暱稱（`MemberNicknameRow`）：點下去是
/// 一個輸入框，預設是目前存的名字，**沒有就空白**——不拿裝置名稱或 Apple ID 名稱來填；上限 40 字。
/// 名字只在之後偵測到的刪除寫進摘要，所以存好不需要同步；也不是家庭資料，不另外要 PIN。
struct CreatorDeviceNameRow: View {
    let code: String

    @Environment(\.doodleTheme) private var theme
    @State private var stored: String?
    @State private var draft = ""
    @State private var isEditing = false

    var body: some View {
        Button {
            draft = stored ?? ""
            isEditing = true
        } label: {
            DoodleSettingsRow(
                icon: "tag.fill",
                iconFill: theme.blue.opacity(0.55),
                title: CreatorDeviceNameText.title,
                subtitle: stored ?? String(localized: "未設定")
            ) {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
                    .parentInkSoft(0.7)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onAppear { stored = CreatorDeviceLabel.stored(code: code) }
        .alert(CreatorDeviceNameText.title, isPresented: $isEditing) {
            TextField(CreatorDeviceNameText.placeholder, text: $draft)
            Button("取消", role: .cancel) {}
            Button("儲存") { save() }
        } message: {
            Text(CreatorDeviceNameText.explanation)
        }
    }

    private func save() {
        CreatorDeviceLabel.set(draft, code: code)
        stored = CreatorDeviceLabel.stored(code: code)
    }
}

// MARK: - 必修 6：同步狀態卡下方的提示

/// 設定頁同步狀態卡下方的雙向同步提示（PR7 驗收必修 6 的表格各列）。
///
/// | 列 | 規格 | 資料來源 |
/// |---|---|---|
/// | 成員記錄寫入錯誤（資料太大／雲端暫時無法接收） | §3.1 | `memberRecordDiagnostic` → `MemberRecordProblem` |
/// | 建立家庭的裝置已超過 N 天沒同步（1.17.1 第二輪 D；取代「超過 90 天沒能傳回」——那些事件仍會送出、仍算進顯示值） | F2 | `memberCreatorQuiet` |
/// | 全勤獎勵超過 7 天還沒合併（1.17.1 第二輪 H，診斷；仍會照常套用） | B1 | `memberLateBonusEvents` |
/// | 家長略過了 N 筆（［知道了］） | §4.6 | `memberSkippedStarEvents` |
/// | 成員的版本比這台新，提示更新 | §3.2 (b) | `creatorMembersNeedingUpgrade` |
/// | 容量踩到底、停止合併成員記錄 | §2.3 | `creatorStoppedAbsorbing` |
/// | A 到上限、新的星星變動暫停套用 | §2.3 | `creatorRefusedAtCapacity` |
/// | 建立者這台超過 90 天沒能發布（［知道了］，1.17.1 第二輪 L2） | §4.4 I5 | `creatorExpiredStarEvents` |
/// | 名單等待允許中、這台的刪除只在這台生效（1.17.1 第二輪 L5） | §3.4 | `memberPendingDeletions` |
///
/// 兩個［知道了］是純資訊提示、不改任何資料，所以不需要 PIN。
struct TwoWaySyncNoticesView: View {

    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var parentStyle
    private var syncService: CloudKitSyncService { .shared }

    /// 經典簡約的主題橘是淡色系、小字在白底上讀不清楚：字改用系統主色、只有圖示用系統橘
    /// （原生的警示寫法）；糖果貼紙／清爽繪本照舊用主題的深橘字。
    private var textColor: Color { parentStyle == .classic ? .primary : theme.orangeText }
    private var iconColor: Color { parentStyle == .classic ? .orange : theme.orangeText }

    /// SettingsView 的守門：一句都沒有就不放這一塊（VStack 不多一格間距，關閉時與 1.16 逐像素相同）。
    @MainActor
    static func hasAny(_ service: CloudKitSyncService) -> Bool {
        MemberRecordProblem.message(for: service.memberRecordDiagnostic) != nil
            || clockAheadMinutes(service) != nil
            || service.memberCreatorQuiet != nil
            || service.memberLateBonusEvents > 0
            || service.memberSkippedStarEvents > 0
            || service.creatorMembersNeedingUpgrade > 0
            || service.creatorStoppedAbsorbing
            || service.creatorRefusedAtCapacity > 0
            || service.creatorExpiredStarEvents > 0
            || service.memberPendingDeletions > 0
    }

    /// 1.17.0 WP-G（規格 §9 F31）：成員路線量到這台時鐘快超過 5 分鐘時的「約 N 分鐘」。
    /// **只在這一輪真的走成員路線時**才有值：開關關閉、1.16 路線、建立者路線、時鐘正常一律 nil。
    @MainActor
    static func clockAheadMinutes(_ service: CloudKitSyncService) -> Int? {
        guard service.twoWaySyncRoute == .member, let ahead = service.memberClockAheadBy else { return nil }
        return MemberClockSkew.minutes(ahead)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let problem = MemberRecordProblem.message(for: syncService.memberRecordDiagnostic) {
                notice(problem, icon: "exclamationmark.icloud.fill")
            }
            if let minutes = Self.clockAheadMinutes(syncService) {
                notice(TwoWaySyncNoticeText.clockAhead(minutes), icon: "clock.arrow.circlepath")
            }
            // 1.17.1 第二輪（D）：「超過 90 天沒能傳回，已不再嘗試」不再成立（事件照樣送、照樣算進顯示值），
            // 改寫建立家庭的裝置多久沒同步、這台有幾顆星星在等它。
            if let quiet = syncService.memberCreatorQuiet {
                notice(TwoWaySyncNoticeText.creatorQuiet(days: quiet.days, stars: quiet.stars),
                       icon: "clock.badge.exclamationmark")
            }
            // 1.17.1 第二輪（H）：超過暫存器 7 天的全勤事件以前會靜默作廢；現在照常套用，這裡只提示一句。
            if syncService.memberLateBonusEvents > 0 {
                notice(TwoWaySyncNoticeText.lateBonus(syncService.memberLateBonusEvents), icon: "calendar.badge.clock")
            }
            if syncService.memberSkippedStarEvents > 0 {
                dismissableNotice(TwoWaySyncNoticeText.skipped(syncService.memberSkippedStarEvents),
                                  icon: "star.slash") {
                    syncService.acknowledgeSkippedStarEvents()
                }
            }
            if syncService.creatorMembersNeedingUpgrade > 0 {
                notice(TwoWaySyncNoticeText.membersNeedUpgrade(syncService.creatorMembersNeedingUpgrade),
                       icon: "arrow.down.app.fill")
            }
            if syncService.creatorStoppedAbsorbing {
                notice(TwoWaySyncNoticeText.stoppedAbsorbing, icon: "externaldrive.fill.badge.exclamationmark")
            }
            if syncService.creatorRefusedAtCapacity > 0 {
                notice(TwoWaySyncNoticeText.appliedSetFull(syncService.creatorRefusedAtCapacity),
                       icon: "tray.full.fill")
            }
            if syncService.creatorExpiredStarEvents > 0 {
                dismissableNotice(TwoWaySyncNoticeText.creatorExpired(syncService.creatorExpiredStarEvents),
                                  icon: "clock.badge.exclamationmark") {
                    syncService.acknowledgeExpiredStarEvents()
                }
            }
            if syncService.memberPendingDeletions > 0 {
                notice(TwoWaySyncNoticeText.pendingDeletions(syncService.memberPendingDeletions), icon: "trash.slash")
            }
        }
    }

    private func notice(_ text: String, icon: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(iconColor)
                .accessibilityHidden(true)
            Text(text)
                .parentFont(.doodleBody(12))
                .foregroundStyle(textColor)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private func dismissableNotice(_ text: String, icon: String,
                                   dismiss: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            notice(text, icon: icon)
            Button {
                dismiss()
            } label: {
                Text("知道了")
            }
            .buttonStyle(.doodle(.ghost))
        }
    }
}

/// 提示文案（純函式，測試直接比對）。
enum TwoWaySyncNoticeText {
    /// WP-G（F31）：成員裝置時鐘偏快。1.17.0 只提示，正式修法排 1.17.1。
    static func clockAhead(_ minutes: Int) -> String {
        String(localized: "這台的時間比實際快約 \(minutes) 分鐘，家長退回的任務可能會跑回待審核。請到「設定 → 一般 → 日期與時間」打開「自動設定」。")
    }

    /// 1.17.3（審查 P3-6）：成員狀態卡——記錄上的那一批已送出，還有 N 筆被上傳視窗延後、在這台排隊。
    /// `time` 是 `SettingsView.timeText` 排好的時間（和「已送出」「已是最新」同一種寫法）。
    static func memberUploadBacklog(waiting: Int, time: String) -> String {
        String(localized: "已送出一批，還有 \(waiting) 筆星星變動在這台排隊，建立家庭的手機合併這一批之後會接著送出（\(time)）。")
    }

    /// 1.17.3（審查 P3-7 的文案）：成員「離開／只清除這台」前，送完一輪還有沒傳回的星星變動。`paused`＝雙向同步暫停中
    /// （開關關閉；和狀態卡「雙向同步暫停中，有 N 筆暫停傳回」同一個判定）：這時「先連上網路再試」送不出去，要等雙向同步
    /// 恢復，照實說。
    static func memberDepartureUnsent(_ count: Int, paused: Bool) -> String {
        paused
            ? String(localized: "這台還有 \(count) 筆星星變動沒有傳回家庭。雙向同步暫停中，要等它恢復才傳得回去；清除之後就送不出去了。")
            : String(localized: "這台還有 \(count) 筆星星變動沒有傳回家庭，清除之後就送不出去了。要先連上網路再試一次嗎？")
    }

    /// 同上，建立者裝置。`paused`＝雙向沒有在這台啟用、而且這一輪走的不是建立者路線（開關關閉）：outbox 不算（效果已照
    /// 1.16 上傳），只剩 journal 的刪除紀錄，它們要等雙向同步恢復、建立者路線發布成功才送得出去。
    static func creatorDepartureUnpublished(_ readiness: MemberDeparture.CreatorReadiness, paused: Bool) -> String {
        paused
            ? String(localized: "這台還有 \(readiness.unpublishedDeletionEntries) 筆刪除紀錄還沒發布給家庭。雙向同步暫停中，要等它恢復才發布得出去；清除之後就送不出去了。")
            : String(localized: "這台還有 \(readiness.unpublishedStarEvents) 筆星星變動、\(readiness.unpublishedDeletionEntries) 筆刪除紀錄還沒發布給家庭，清除之後就送不出去了。要先連上網路再試一次嗎？")
    }

    /// 1.17.1 第二輪（D）：設定頁同步卡（N ≥ 1）。總覽橫幅用下面兩句拆成標題與說明。
    static func creatorQuiet(days: Int, stars: Int) -> String {
        String(localized: "建立家庭的裝置已超過 \(days) 天沒同步，這台的 \(stars) 顆星星要等它打開 App 才會進家庭資料。")
    }

    static func creatorQuietTitle(days: Int) -> String {
        String(localized: "建立家庭的裝置已超過 \(days) 天沒同步")
    }

    static func creatorQuietDetail(stars: Int) -> String {
        String(localized: "這台的 \(stars) 顆星星要等它打開 App 才會進家庭資料。")
    }

    /// 1.17.1 第二輪（H）。
    static func lateBonus(_ count: Int) -> String {
        String(localized: "有 \(count) 筆每日完成獎勵超過 7 天還沒合併，建立家庭的裝置打開 App 後仍會照常加進家庭資料。")
    }

    static func expired(_ count: Int) -> String {
        String(localized: "有 \(count) 筆星星變動超過 90 天沒能傳回，已不再嘗試。")
    }

    /// 1.17.1 第二輪 L2：建立者這台記下、超過 90 天沒能發布到家庭資料的事件。
    static func creatorExpired(_ count: Int) -> String {
        String(localized: "這台記下的 \(count) 筆星星變動超過 90 天沒能發布到家庭資料，已不再嘗試。")
    }

    /// 1.17.1 第二輪 L5：名單還在等待允許，這台的刪除只在這台生效。
    static func pendingDeletions(_ count: Int) -> String {
        String(localized: "這台刪除的 \(count) 筆資料要等家長允許這台之後才會同步，在那之前其他裝置仍看得到。")
    }

    static func skipped(_ count: Int) -> String {
        String(localized: "家長略過了 \(count) 筆星星變動，這些星星不會加進家庭資料。")
    }

    static func membersNeedUpgrade(_ count: Int) -> String {
        String(localized: "有 \(count) 位家長用的點點任務比這台新，要把這台更新到最新版，才能合併他們的修改。")
    }

    static var stoppedAbsorbing: String {
        String(localized: "家庭資料快要超過雲端單筆記錄的上限，暫停合併其他家長的修改（修改仍保留在他們的裝置上，不會遺失）。")
    }

    static func appliedSetFull(_ count: Int) -> String {
        String(localized: "已套用的星星變動紀錄到達上限，有 \(count) 筆新的星星變動暫停套用（仍保留在各裝置上，不會遺失）。")
    }
}

// MARK: - 必修 6：最近 30 天寫過這個家庭的舊版裝置（§4.7 最後一條）

/// 建立者裝置設定頁 iCloud 同步區的「舊版裝置」清單：裝置名稱（1.16 起記錄上寫的是識別碼，
/// 看起來像 UUID 的一律不顯示，改寫「舊版裝置」）＋最後寫入時間＋「請把家裡所有裝置更新到最新版」。
/// 資料來源 `LegacyOverwriteStore.recentWriters`（只有建立者路線的 `noteCreatorRound` 會寫）。
struct LegacyWritersCard: View {
    let writers: [LegacyOverwriteStore.Writer]

    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var parentStyle

    /// 同 `TwoWaySyncNoticesView`：經典簡約用系統主色字＋系統橘圖示，B／C 用主題深橘。
    private var warningText: Color { parentStyle == .classic ? .primary : theme.orangeText }
    private var warningIcon: Color { parentStyle == .classic ? .orange : theme.orangeText }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(warningIcon)
                    .accessibilityHidden(true)
                Text("家裡有裝置還在使用舊版的點點任務")
                    .parentFont(.doodleHandwrite(15))
                    .parentInk()
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            Text("建立家庭的 Apple ID 上，最近 30 天有舊版裝置寫過家庭資料。舊版寫回時可能蓋掉剛套用的星星變動；收到小孩的刪除時，也會立刻永久刪除，包括日記。")
                .parentFont(.doodleBody(12))
                .parentInkSoft()
                .fixedSize(horizontal: false, vertical: true)
            ForEach(Array(writers.enumerated()), id: \.offset) { _, writer in
                VStack(alignment: .leading, spacing: 2) {
                    Text(Self.name(of: writer))
                        .parentFont(.doodleBody(13))
                        .parentInk()
                    if let writtenAt = writer.lastWrittenAt {
                        Text("最後寫入：\(FamilyMembersView.dateText(writtenAt))")
                            .parentFont(.doodleBody(12))
                            .parentInkSoft()
                    }
                }
                .accessibilityElement(children: .combine)
            }
            Text("請把家裡所有裝置更新到最新版。")
                .parentFont(.doodleBody(12))
                .foregroundStyle(warningText)
                .fixedSize(horizontal: false, vertical: true)
            // 1.17.4 第 3 項 3b：≤1.7 的［套用］會整份覆蓋那台的資料，同一個 Apple ID 經 iCloud 帶進這台（救不回來）。
            Text(Self.skipLegacyApplyHint)
                .parentFont(.doodleBody(12))
                .foregroundStyle(warningText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// 1.17.4 第 3 項 3b：舊版裝置清單與 §4.7 舊版覆寫卡共用的一句。
    static var skipLegacyApplyHint: String {
        String(localized: "舊版裝置若跳出「收到同步資料」，請按［略過］、不要按［套用］，並盡快更新到最新版。")
    }

    /// 顯示名；1.16 的識別碼（UUID 形狀）或沒有名字 → 「舊版裝置」。
    static func name(of writer: LegacyOverwriteStore.Writer) -> String {
        LegacyOverwriteStore.displayName(writer.deviceName) ?? String(localized: "舊版裝置")
    }
}

// MARK: - 必修 4：雙向同步前的備份（§6.2 第 1 步）

/// 一份 §6 啟用前的備份檔（`PreActivationBackup/<code>-<日期>.json`）。
struct PreActivationBackupEntry: Identifiable, Sendable, Equatable {
    let url: URL
    let savedAt: Date
    let byteCount: Int
    var id: URL { url }

    /// 讀目錄（新的排前面）。不存在或讀不到就是空的。
    static func load(in directory: URL? = nil) -> [PreActivationBackupEntry] {
        PreActivationBackup.files(in: directory).map { url in
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            return PreActivationBackupEntry(url: url,
                                            savedAt: values?.contentModificationDate ?? .distantPast,
                                            byteCount: values?.fileSize ?? 0)
        }
    }
}

/// 設定頁「資料管理 → 雙向同步前的備份」（PR7 驗收必修 4；規格 §6.2 第 1 步「設定頁可以分享這個檔案」）。
///
/// §6 檢視畫面寫的路徑就是這一頁（`MemberActivationView.backupHint` 用同一組字串，測試釘住）。
/// 每一份都能分享（存到「檔案」、AirDrop…）；要把被移除的修改拿回來，用既有的「匯入家庭資料」
/// 選這個檔案（匯入是合併、較新的變更為準，不會整批覆蓋）。
///
/// 1.17.1：每一份多一個「還原這份備份的星星」（PIN → 讀檔 → 清單「小明 37 → 42（+5）」→［還原］）。
/// 匯入救不回星星（canonicalWins 已經把星星時鐘換成家庭資料的舊時鐘，之後加扣過星的話這台的時鐘比備份新），
/// 所以星星另外走 `PreActivationStarRestore`：只補備份比現在多的差額、只動星星、絕不減星。
struct PreActivationBackupsView: View {
    let entries: [PreActivationBackupEntry]

    @Environment(\.doodleTheme) private var theme
    @Environment(\.modelContext) private var modelContext
    @Query private var families: [Family]
    @Query private var allProfiles: [UserProfile]

    /// 1.17.1 還原星星：PIN 關卡要還原的那一份。
    @State private var restoreTarget: PreActivationBackupEntry?
    /// 讀檔成功、有東西可以還原：等家長看過清單按［還原］。
    @State private var restorePlan: StarRestorePlan?
    /// 結果或錯誤（不可靜默）。
    @State private var restoreNotice: StarRestoreNotice?
    @State private var isRestoring = false

    static var title: String { String(localized: "雙向同步前的備份") }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("開始雙向同步之前，這台自動存下的完整家庭資料。可以分享給自己保存；要把被移除的修改拿回來，用「匯入家庭資料」選這個檔案（匯入是合併，較新的變更為準，不會整批覆蓋）。")
                    .parentFont(.doodleBody(14))
                    .parentInkSoft()
                    .fixedSize(horizontal: false, vertical: true)
                if !entries.isEmpty {
                    Text("只想拿回星星的話，按「還原這份備份的星星」：備份裡比現在多的星星會補回來，不會動其他資料，也不會減少任何星星。")
                        .parentFont(.doodleBody(14))
                        .parentInkSoft()
                        .fixedSize(horizontal: false, vertical: true)
                }

                if entries.isEmpty {
                    Text("目前沒有備份檔。")
                        .parentFont(.doodleBody(15))
                        .parentInk()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                        .doodleCardStyle(background: theme.paper)
                        .doodleShadowOffsetPadding()
                } else {
                    ForEach(entries) { entry in
                        row(entry)
                    }
                }
            }
            .padding(20)
            .alert(String(localized: "還原這份備份的星星"), isPresented: Binding(
                get: { restorePlan != nil },
                set: { if !$0 { restorePlan = nil } }
            ), presenting: restorePlan) { plan in
                Button(String(localized: "還原")) { performRestore(plan) }
                Button("取消", role: .cancel) { restorePlan = nil }
            } message: { plan in
                Text(Self.restoreSummary(plan.items, familyStars: plan.familyStars))
            }
        }
        .background { DoodlePaperBackground() }
        .navigationTitle(Self.title)
        .navigationBarTitleDisplayMode(.inline)
        .parentToolbarBackground()
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text(Self.title)
                    .parentFont(.doodleTitle(20))
                    .parentInk()
            }
        }
        .parentTint()
        .sheet(item: $restoreTarget) { entry in
            if let family = families.primary {
                ParentPINGateSheet(
                    family: family,
                    subtitle: String(localized: "還原星星會改動小孩的星星，請輸入家長 PIN。")
                ) {
                    let url = entry.url
                    // PIN sheet 收起之後再讀檔、出清單（同一個 0.35 秒延遲，SwiftUI 才不會吞掉轉場中的呈現）。
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        Task { @MainActor in await prepareRestore(url) }
                    }
                }
            }
        }
        .alert(restoreNotice?.title ?? "", isPresented: Binding(
            get: { restoreNotice != nil },
            set: { if !$0 { restoreNotice = nil } }
        ), presenting: restoreNotice) { _ in
            Button("確定", role: .cancel) { restoreNotice = nil }
        } message: { notice in
            Text(notice.message)
        }
    }

    // MARK: 1.17.1 還原星星

    /// 現在要比對的小孩（不含等家長決定刪除的小孩：他的事件只會被擱著）。
    private var restorableChildren: [UserProfile] {
        let hidden = PendingChildDeletions.ids()
        return allProfiles.filter { $0.role == .child && !hidden.contains($0.id) }
    }

    /// PIN 過了：讀檔 → 算清單。讀不到／解不開要明說；沒有比現在多就說沒有、不動資料。
    /// 1.17.1 第二輪（F6）：這份備份已經還原過的小孩不再列（同一份備份對同一個小孩只補一次）；
    /// 確認視窗多一行「家庭資料目前 N 顆」（讀一次 family-<code>，讀不到就不寫那一行）。
    private func prepareRestore(_ url: URL) async {
        do {
            let backup = try PreActivationStarRestore.loadBackup(at: url)
            let planned = PreActivationStarRestore.plan(backup: backup, children: restorableChildren)
            let backupName = url.lastPathComponent
            let done = PreActivationStarRestore.alreadyRestored(
                planned, backupName: backupName, recorded: PreActivationStarRestore.knownRestoreIds())
            let items = planned.filter { !done.contains($0.childId) }
            if items.isEmpty {
                restoreNotice = StarRestoreNotice(
                    title: String(localized: "還原這份備份的星星"),
                    message: done.isEmpty
                        ? String(localized: "這份備份的星星沒有比現在多，不需要還原。")
                        : String(localized: "這份備份的星星已經還原過了，同一份備份不會再補一次。"))
            } else {
                let code = UserDefaults.standard.string(forKey: "familyCode") ?? ""
                let familyStars = ProcessInfo.processInfo.arguments.contains("-screenshotMode")
                    ? nil : await CloudKitSyncService.shared.canonicalCurrentStars(code: code)
                restorePlan = StarRestorePlan(items: items, backupName: backupName, familyStars: familyStars ?? [:])
            }
        } catch {
            restoreNotice = StarRestoreNotice(
                title: String(localized: "無法還原星星"),
                message: (error as? LocalizedError)?.errorDescription
                    ?? PreActivationStarRestore.RestoreError.unreadable.localizedDescription)
        }
    }

    /// ［還原］：逐位 `PointsService.adjustStars` → 存檔 → commit → 同步。失敗整批回捲並顯示錯誤。
    private func performRestore(_ plan: StarRestorePlan) {
        guard !isRestoring else { return }
        isRestoring = true
        restorePlan = nil
        let notice: StarRestoreNotice
        do {
            // 差額以按下［還原］當下的星數重算（確認前可能已經同步過）；結果提示照實際補的數字寫。
            // 事件 id 由（備份檔名、小孩）推導（F6）：同一份備份對同一個小孩只補一次。
            let restored = try PreActivationStarRestore.apply(plan.items, backupName: plan.backupName,
                                                              children: restorableChildren,
                                                              context: modelContext)
            if restored.isEmpty {
                notice = StarRestoreNotice(
                    title: String(localized: "還原這份備份的星星"),
                    message: String(localized: "這份備份的星星沒有比現在多，不需要還原。"))
            } else {
                if let family = families.primary {
                    CloudKitSyncService.shared.sync(family: family, profiles: allProfiles, context: modelContext)
                }
                notice = StarRestoreNotice(
                    title: String(localized: "還原這份備份的星星"),
                    message: ([String(localized: "星星已經還原，會同步給全家。")]
                              + Self.restoreLines(restored)).joined(separator: "\n"))
            }
        } catch {
            notice = StarRestoreNotice(
                title: String(localized: "無法還原星星"),
                message: (error as? LocalizedError)?.errorDescription
                    ?? PreActivationStarRestore.RestoreError.saveFailed.localizedDescription)
        }
        isRestoring = false
        // 確認的 alert 收起之後再出結果。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { restoreNotice = notice }
    }

    /// 確認清單：每位小孩的變動行（＋「家庭資料目前 N 顆」，F6）＋ 最後一行說明。
    /// - Parameter familyStars: canonical 每個小孩的目前星星；讀不到（離線）就是空的、不寫那一行。
    ///   家長看得到「家庭資料其實已經是 42 顆」時，就不會在另一台的匯入還沒發布前又補一次。
    static func restoreSummary(_ items: [PreActivationStarRestore.Item],
                               familyStars: [UUID: Int] = [:]) -> String {
        var lines: [String] = []
        for item in items {
            lines.append(contentsOf: restoreLines([item]))
            if let family = familyStars[item.childId] {
                lines.append(String(localized: "\(item.name)：家庭資料目前 \(family) 顆"))
            }
        }
        return (lines + [String(localized: "差額會記成星星調整，同步給全家；只會補星，不會減少任何星星。")])
            .joined(separator: "\n")
    }

    /// 「小明 37 → 42（+5）」，累積星星有差再多一行（確認清單與結果提示共用）。
    static func restoreLines(_ items: [PreActivationStarRestore.Item]) -> [String] {
        var lines: [String] = []
        for item in items {
            if item.dCur > 0 {
                lines.append(String(localized: "\(item.name) \(item.currentStars) → \(item.backupStars)（+\(item.dCur)）"))
            }
            if item.dTot > 0 {
                lines.append(String(localized: "\(item.name) 累積星星 \(item.currentTotal) → \(item.backupTotal)（+\(item.dTot)）"))
            }
        }
        return lines
    }

    private func row(_ entry: PreActivationBackupEntry) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            entrySummary(entry)
            Button {
                restoreTarget = entry
            } label: {
                Label("還原這份備份的星星", systemImage: "star.circle")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.doodle(.ghost, fullWidth: true))
            .disabled(isRestoring || families.isEmpty)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle(background: theme.cream)
        .doodleShadowOffsetPadding()
    }

    private func entrySummary(_ entry: PreActivationBackupEntry) -> some View {
        HStack(spacing: 12) {
            DoodleIconBadge(systemName: "externaldrive.fill", tint: theme.ink,
                            fill: theme.green.opacity(0.5), size: 36)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                // 日期一行、時間＋大小一行：中日文的「上午／中午」不會把一個時間拆成兩行。
                Text(entry.savedAt.formatted(date: .abbreviated, time: .omitted))
                    .parentFont(.doodleHandwrite(16))
                    .parentInk()
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text(verbatim: entry.savedAt.formatted(date: .omitted, time: .shortened) + " · "
                     + ByteCountFormatter.string(fromByteCount: Int64(entry.byteCount), countStyle: .file))
                    .parentFont(.doodleBody(12))
                    .parentInkSoft()
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            // 只放圖示（系統的分享慣例）：文字鈕在英文會被擠成兩行；VoiceOver 念「分享」。
            ShareLink(item: entry.url) {
                Image(systemName: "square.and.arrow.up")
                    .font(.body.weight(.semibold))
            }
            .buttonStyle(.doodle(.ghost))
            .accessibilityLabel(String(localized: "分享"))
        }
    }
}

/// 1.17.1 還原星星：等家長確認的清單。
struct StarRestorePlan: Identifiable {
    let id = UUID()
    let items: [PreActivationStarRestore.Item]
    /// 1.17.1 第二輪（F6）：備份檔名（事件 id 由它和小孩推導）。
    var backupName: String? = nil
    /// 1.17.1 第二輪（F6）：canonical 每個小孩的目前星星（確認視窗「家庭資料目前 N 顆」）。
    var familyStars: [UUID: Int] = [:]
}

/// 1.17.1 還原星星：結果或錯誤的提示。
struct StarRestoreNotice: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}
