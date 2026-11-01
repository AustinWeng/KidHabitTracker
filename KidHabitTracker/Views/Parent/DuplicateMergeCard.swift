import SwiftUI
import SwiftData

// MARK: - 1.17.4 D3：重複資料的合併卡
//
// 總覽頂端橫幅（`DashboardView`）與「設定 → 小孩管理」共用這一張卡。偵測（`DuplicateFamilyDetector.scan`）直接從
// `@Query` 算，合併由家長按［合併］＋PIN 觸發（`DuplicateFamilyMerge.runPhaseOne`）；第二階段由 App 自己在時機到了
// 之後做。同名不同 id 只出資訊卡，不給合併按鈕。

/// 合併卡的文案（全部三語；key＝zh-Hant 原文，`DuplicateFamilyDetectorTests` 逐一確認三語都在）。
enum DuplicateMergeCopy {
    static let bannerChildrenKey = "這台裝置上%@各有 %lld 份資料（可能是 iCloud 從同一個 Apple ID 的另一台裝置帶來的）。"
    static let bannerFamiliesKey = "這台裝置上同一個家庭有 %lld 份資料（可能是 iCloud 從同一個 Apple ID 的另一台裝置帶來的）。"
    static let reviewAndMergeKey = "檢視並合併"
    static let titleKey = "重複的資料"
    static let explanationKey = "合併後保留最早建立的那一份，其他份的任務、兌換、成長、約定、日記都搬過去；星星預設採最近更新的那一份，可以改。"
    static let pinNoteKey = "合併需要家長 PIN，任何一份家庭資料的 PIN 都可以。合併後家庭名稱與 PIN 以保留的那一份為準。"
    static let familyLineKey = "所屬家庭：%@（%@ 建立）"
    static let hasPhotoKey = "有照片"
    static let noPhotoKey = "沒有照片"
    static let starsLineKey = "星星 %lld／累積 %lld"
    static let countsLineKey = "任務紀錄 %lld 筆・兌換 %lld 筆・日記 %lld 筆"
    static let keeperBadgeKey = "保留這一份"
    static let starsPickerKey = "合併後的星星"
    static let exportDiaryKey = "先匯出日記"
    static let mergeKey = "合併"
    static let undecidedKey = "這幾份的內容完全相同，無法判斷要保留哪一份，這次先不合併。"
    static let sameNameKey = "「%@」有 %lld 位，資料各自獨立。如果是同一個孩子，請保留紀錄較多的一位，另一位在確認他的日記已匯出後再刪除。"
    static let doneTitleKey = "合併完成"
    /// 審查補修：第二階段預設關閉，不承諾自動移除。
    static let doneMessageKey = "已經合併成一份。合併時清空的資料暫時留在這台，畫面上不會再出現。"
    /// 審查補修 P3-10：橫幅逐位列出份數。
    static let bannerItemKey = "%@ %lld 份"
    static let bannerListKey = "這台裝置上有重複的資料：%@（可能是 iCloud 從同一個 Apple ID 的另一台裝置帶來的）。"
    /// 審查補修 P3-10：顯示那一列的建立時間（不是家庭的）。
    static let rowLineKey = "所屬家庭：%@・這一份 %@ 建立"
    /// 審查補修 P3-10：判斷不出保留列的那一位。
    static let undecidedChildKey = "「%@」的幾份內容完全相同，無法判斷要保留哪一份，這一位先不合併。"
    static let failedTitleKey = "合併失敗"
    static let pinPromptKey = "輸入家長 PIN 以合併重複的資料。"
    static let starsNotAdjustedKey = "「%@」的星星沒有改成你選的值，請到小孩管理用「校正星星」再調一次。"
    static let backupFailedKey = "合併前的備份沒有寫成功，資料沒有任何變動，請再試一次。"
    static let saveFailedKey = "合併沒有存成功，資料沒有任何變動，請再試一次。"

    /// 測試用：所有 key。
    static let allKeys: [String] = [
        bannerChildrenKey, bannerFamiliesKey, reviewAndMergeKey, titleKey, explanationKey, pinNoteKey,
        familyLineKey, hasPhotoKey, noPhotoKey, starsLineKey, countsLineKey, keeperBadgeKey, starsPickerKey,
        exportDiaryKey, mergeKey, undecidedKey, sameNameKey, doneTitleKey, doneMessageKey, failedTitleKey,
        pinPromptKey, starsNotAdjustedKey, backupFailedKey, saveFailedKey,
        bannerItemKey, bannerListKey, rowLineKey, undecidedChildKey,
    ]

    static func text(_ key: String) -> String {
        Bundle.main.localizedString(forKey: key, value: key, table: "Localizable")
    }

    static func format(_ key: String, _ args: CVarArg...) -> String {
        String(format: text(key), locale: Locale.current, arguments: args)
    }

    /// 總覽橫幅的一句話（nil＝不用出橫幅）。
    static func bannerText(for scan: DuplicateScan) -> String? {
        if !scan.duplicateChildren.isEmpty {
            // 審查補修 P3-10：逐位列出（哥哥 2 份、弟弟 3 份），不取最大值。
            let items = scan.duplicateChildren.map { group in
                format(bannerItemKey, group.rows.first?.name ?? "", group.rows.count)
            }
            return format(bannerListKey, ListFormatter.localizedString(byJoining: items))
        }
        if scan.hasMultipleFamilies {
            return format(bannerFamiliesKey, scan.familyGroup.count)
        }
        return nil
    }
}

/// 總覽頂端的橫幅：點了打開合併卡。
struct DuplicateMergeBanner: View {
    @Query private var families: [Family]
    @Environment(\.doodleTheme) private var theme
    @State private var showCard = false
    /// 合併卡開著的期間（合併完成後偵測已經是空的）橫幅仍要在，sheet 與完成提示才不會跟著消失。
    @State private var lastText: String?

    var body: some View {
        let scan = DuplicateFamilyDetector.scan(families: families)
        let current = DuplicateMergeCopy.bannerText(for: scan)
        if let text = current ?? (showCard ? lastText : nil) {
            Button {
                lastText = text
                showCard = true
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "person.2.badge.gearshape.fill")
                        .font(.title3)
                        .foregroundStyle(theme.orange)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(text)
                            .parentFont(.doodleBody(14))
                            .parentInk()
                            .fixedSize(horizontal: false, vertical: true)
                        Text(DuplicateMergeCopy.text(DuplicateMergeCopy.reviewAndMergeKey))
                            .parentFont(.doodleHandwrite(15))
                            .foregroundStyle(theme.orange)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").parentInkSoft()
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .doodleCardStyle(background: theme.cream)
                .doodleShadowOffsetPadding()
            }
            .buttonStyle(.plain)
            .sheet(isPresented: $showCard) {
                NavigationStack {
                    ScrollView {
                        DuplicateMergeCard()
                            .padding(16)
                    }
                    .navigationTitle(DuplicateMergeCopy.text(DuplicateMergeCopy.titleKey))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(String(localized: "關閉")) { showCard = false }
                        }
                    }
                }
            }
        }
    }
}

/// 合併卡本體（總覽橫幅的 sheet 與「設定 → 小孩管理」共用）。沒有重複時什麼都不畫。
struct DuplicateMergeCard: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(AppState.self) private var appState
    @Environment(\.doodleTheme) private var theme
    @Query private var families: [Family]
    @Query private var allProfiles: [UserProfile]
    @AppStorage("familyCode") private var familyCode = ""

    /// 家長改選的星星（小孩 id → 選的那一列的 persistentModelID）。
    @State private var starPick: [UUID: PersistentIdentifier] = [:]
    @State private var showPIN = false
    @State private var doneMessage: String?
    @State private var errorMessage: String?

    var body: some View {
        let scan = DuplicateFamilyDetector.scan(families: families)
        VStack(alignment: .leading, spacing: 12) {
            if scan.needsMerge {
                mergeSection(scan)
            }
            ForEach(scan.sameNameDifferentId) { group in
                infoCard(DuplicateMergeCopy.format(DuplicateMergeCopy.sameNameKey, group.name, group.childIds.count))
            }
        }
        .alert(DuplicateMergeCopy.text(DuplicateMergeCopy.doneTitleKey), isPresented: Binding(
            get: { doneMessage != nil }, set: { if !$0 { doneMessage = nil } }
        )) {
            Button(String(localized: "好"), role: .cancel) { doneMessage = nil }
        } message: {
            Text(doneMessage ?? "")
        }
        .alert(DuplicateMergeCopy.text(DuplicateMergeCopy.failedTitleKey), isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
        )) {
            Button(String(localized: "好"), role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    @ViewBuilder
    private func mergeSection(_ scan: DuplicateScan) -> some View {
        let plan = DuplicateMergePlan.make(scan: scan)
        VStack(alignment: .leading, spacing: 12) {
            Text(DuplicateMergeCopy.bannerText(for: scan) ?? "")
                .parentFont(.doodleHandwrite(17))
                .parentInk()
                .fixedSize(horizontal: false, vertical: true)
            ForEach(scan.duplicateChildren) { group in
                childBlock(group, plan: plan)
                // 審查補修 P3-10：這一位判斷不出保留列（內容全同）就說明這次不合併他。
                if plan?.undecidedChildIds.contains(group.childId) ?? false {
                    Text(DuplicateMergeCopy.format(DuplicateMergeCopy.undecidedChildKey, group.rows.first?.name ?? ""))
                        .parentFont(.doodleBody(12))
                        .parentInk()
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Text(DuplicateMergeCopy.text(DuplicateMergeCopy.explanationKey))
                .parentFont(.doodleBody(13))
                .parentInkSoft()
                .fixedSize(horizontal: false, vertical: true)
            if let plan {
                Text(DuplicateMergeCopy.text(DuplicateMergeCopy.pinNoteKey))
                    .parentFont(.doodleBody(12))
                    .parentInkSoft()
                    .fixedSize(horizontal: false, vertical: true)
                if scan.duplicateChildren.contains(where: { $0.rows.contains { !($0.diaryEntries ?? []).isEmpty } }) {
                    NavigationLink {
                        DiaryExportView(preselectedChildID: scan.duplicateChildren.first?.childId)
                    } label: {
                        Label(DuplicateMergeCopy.text(DuplicateMergeCopy.exportDiaryKey), systemImage: "book.closed.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.doodle(.ghost, fullWidth: true))
                }
                Button {
                    showPIN = true
                } label: {
                    Label(DuplicateMergeCopy.text(DuplicateMergeCopy.mergeKey), systemImage: "arrow.triangle.merge")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.doodle(.primary, fullWidth: true))
                .sheet(isPresented: $showPIN) {
                    ParentPINGateSheet(
                        family: plan.keeperFamily,
                        subtitle: DuplicateMergeCopy.text(DuplicateMergeCopy.pinPromptKey),
                        onVerified: {},
                        onVerifiedProof: { proof in runMerge(proof: proof) },
                        alsoAccept: plan.loserFamilies
                    )
                }
            } else {
                Text(DuplicateMergeCopy.text(DuplicateMergeCopy.undecidedKey))
                    .parentFont(.doodleBody(13))
                    .parentInk()
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle(background: theme.cream)
        .doodleShadowOffsetPadding()
    }

    @ViewBuilder
    private func childBlock(_ group: DuplicateScan.ChildGroup, plan: DuplicateMergePlan?) -> some View {
        let merge = plan?.children.first { $0.childId == group.childId }
        VStack(alignment: .leading, spacing: 8) {
            ForEach(group.rows, id: \.persistentModelID) { row in
                rowSummary(row, isKeeper: merge?.keeper === row)
            }
            if let merge, Set(merge.rows.map { "\($0.currentStars)/\($0.totalStarsEarned)" }).count > 1 {
                Picker(DuplicateMergeCopy.text(DuplicateMergeCopy.starsPickerKey), selection: Binding(
                    get: { starPick[group.childId] ?? defaultRow(merge)?.persistentModelID },
                    set: { starPick[group.childId] = $0 }
                )) {
                    ForEach(merge.rows, id: \.persistentModelID) { row in
                        Text("\(row.family?.name ?? "-") · "
                             + DuplicateMergeCopy.format(DuplicateMergeCopy.starsLineKey, row.currentStars, row.totalStarsEarned))
                            .tag(Optional(row.persistentModelID))
                    }
                }
                .pickerStyle(.menu)
            }
        }
    }

    private func rowSummary(_ row: UserProfile, isKeeper: Bool) -> some View {
        // 審查補修 P3-10：那一列自己的建立時間（同一個家庭的兩份要分得出來）。
        let created = row.createdAt.formatted(date: .abbreviated, time: .shortened)
        let tasks = (row.assignments ?? []).flatMap { $0.instances ?? [] }.count + (row.makeupInstances ?? []).count
        return HStack(alignment: .top, spacing: 10) {
            AvatarView(name: row.name, iconName: row.avatarName, size: 36, showLabel: false, imageData: row.avatarImageData)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(row.name).parentFont(.doodleHandwrite(15)).parentInk()
                    if isKeeper {
                        Text(DuplicateMergeCopy.text(DuplicateMergeCopy.keeperBadgeKey))
                            .parentFont(.doodleBody(11))
                            .foregroundStyle(theme.orange)
                    }
                }
                Text(DuplicateMergeCopy.format(DuplicateMergeCopy.rowLineKey, row.family?.name ?? "-", created))
                Text(DuplicateMergeCopy.text(row.avatarImageData == nil ? DuplicateMergeCopy.noPhotoKey : DuplicateMergeCopy.hasPhotoKey)
                     + " · " + DuplicateMergeCopy.format(DuplicateMergeCopy.starsLineKey, row.currentStars, row.totalStarsEarned))
                Text(DuplicateMergeCopy.format(DuplicateMergeCopy.countsLineKey, tasks, (row.redemptions ?? []).count,
                                               (row.diaryEntries ?? []).count))
            }
            .parentFont(.doodleBody(12))
            .parentInkSoft()
            Spacer(minLength: 0)
        }
    }

    private func infoCard(_ text: String) -> some View {
        Text(text)
            .parentFont(.doodleBody(14))
            .parentInk()
            .fixedSize(horizontal: false, vertical: true)
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .doodleCardStyle(background: theme.cream)
            .doodleShadowOffsetPadding()
    }

    private func defaultRow(_ merge: DuplicateMergePlan.ChildMerge) -> UserProfile? {
        DuplicateFamilyDetector.defaultStarsRow(merge.rows)
    }

    /// PIN 通過之後：用當下的資料重算計畫（畫面上的可能已經舊了）→ 第一階段 → 目前身分若是被併掉的那一列就換成
    /// 保留列 → 同步一輪。
    private func runMerge(proof: ParentPINProof) {
        guard let plan = DuplicateMergePlan.make(scan: DuplicateFamilyDetector.scan(families: families)) else { return }
        var choices: [UUID: DuplicateStarChoice] = [:]
        for merge in plan.children {
            guard let picked = starPick[merge.childId],
                  let row = merge.rows.first(where: { $0.persistentModelID == picked }) else { continue }
            choices[merge.childId] = DuplicateStarChoice(currentStars: row.currentStars, totalStarsEarned: row.totalStarsEarned)
        }
        do {
            let outcome = try DuplicateFamilyMerge.runPhaseOne(plan, proof: proof, starChoices: choices,
                                                               code: familyCode, context: modelContext)
            if let current = appState.currentProfile, let keeper = outcome.replacement(for: current) {
                appState.currentProfile = keeper
            }
            starPick = [:]
            var message = DuplicateMergeCopy.text(DuplicateMergeCopy.doneMessageKey)
            for id in outcome.starAdjustFailures {
                let name = plan.children.first { $0.childId == id }?.keeper.name ?? ""
                message += "\n" + DuplicateMergeCopy.format(DuplicateMergeCopy.starsNotAdjustedKey, name)
            }
            doneMessage = message
            if let family = families.primary {
                CloudKitSyncService.shared.sync(family: family, profiles: allProfiles, context: modelContext)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
