import SwiftUI
import SwiftData

// MARK: - 1.17.5 第二段：重複範本／獎勵的整理卡
//
// 已經按過 1.17.4 合併的家庭不會再出合併卡（輸家變空殼、不算同一群），但主家庭裡還有同標題不同 id 的範本／獎勵
// 與重複的指派。偵測（`DuplicateCatalogDetector.scan`）直接從 `@Query` 算；整理由家長按［整理］＋PIN 觸發
// （`DuplicateCatalogMerge.run`），之後同步一輪。寫法比照 `DuplicateMergeCard`。

/// 整理卡的文案（全部三語；key＝zh-Hant 原文）。
enum DuplicateCatalogCopy {
    static let titleKey = "有重複的範本或獎勵"
    static let explanationKey = "這個家庭有 %lld 組重複的範本、%lld 組重複的獎勵、%lld 筆重複的指派。整理後每組只留最早建立的那一份，任務指派與兌換紀錄會搬到留下的那份，星星和已核准的紀錄不受影響。"
    static let groupLineKey = "%@ ×%lld"
    static let tidyKey = "整理"
    static let reviewAndTidyKey = "檢視並整理"
    static let doneKey = "已整理：範本 %lld 組、獎勵 %lld 組、指派 %lld 筆"
    static let failedTitleKey = "整理失敗"
    static let pinPromptKey = "輸入家長 PIN 以整理重複的範本與獎勵。"
    /// 既有字串（區段標題）。
    static let templatesHeaderKey = "任務範本"
    static let rewardsHeaderKey = "獎勵"

    /// 測試用：這一段新增的 key。
    static let newKeys: [String] = [
        titleKey, explanationKey, groupLineKey, tidyKey, reviewAndTidyKey, doneKey, failedTitleKey, pinPromptKey,
    ]

    static func text(_ key: String) -> String {
        Bundle.main.localizedString(forKey: key, value: key, table: "Localizable")
    }

    static func format(_ key: String, _ args: CVarArg...) -> String {
        String(format: text(key), locale: Locale.current, arguments: args)
    }
}

/// 總覽頂端的橫幅：點了打開整理卡。
struct DuplicateCatalogBanner: View {
    @Query private var families: [Family]
    @Environment(\.doodleTheme) private var theme
    @State private var showCard = false

    var body: some View {
        let scan = DuplicateCatalogDetector.scan(family: families.filter { !$0.isDeleted }.primary)
        // 整理卡開著的期間（整理完成後偵測已經是空的）橫幅仍要在，sheet 與完成提示才不會跟著消失。
        if scan.needsTidy || showCard {
            Button {
                showCard = true
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "doc.on.doc.fill")
                        .font(.title3)
                        .foregroundStyle(theme.orange)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(DuplicateCatalogCopy.text(DuplicateCatalogCopy.titleKey))
                            .parentFont(.doodleBody(14))
                            .parentInk()
                            .fixedSize(horizontal: false, vertical: true)
                        Text(DuplicateCatalogCopy.text(DuplicateCatalogCopy.reviewAndTidyKey))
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
                        DuplicateCatalogCard()
                            .padding(16)
                    }
                    .navigationTitle(DuplicateCatalogCopy.text(DuplicateCatalogCopy.titleKey))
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

/// 整理卡本體（總覽橫幅的 sheet 與「設定 → 小孩管理」共用）。沒有重複時什麼都不畫。
struct DuplicateCatalogCard: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.doodleTheme) private var theme
    @Query private var families: [Family]
    @Query private var allProfiles: [UserProfile]

    @State private var showPIN = false
    @State private var doneMessage: String?
    @State private var errorMessage: String?

    private var primary: Family? { families.filter { !$0.isDeleted }.primary }

    var body: some View {
        let scan = DuplicateCatalogDetector.scan(family: primary)
        VStack(alignment: .leading, spacing: 12) {
            if scan.needsTidy, let family = primary {
                tidySection(scan, family: family)
            }
        }
        .alert(doneMessage ?? "", isPresented: Binding(
            get: { doneMessage != nil }, set: { if !$0 { doneMessage = nil } }
        )) {
            Button(String(localized: "好"), role: .cancel) { doneMessage = nil }
        }
        .alert(DuplicateCatalogCopy.text(DuplicateCatalogCopy.failedTitleKey), isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
        )) {
            Button(String(localized: "好"), role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    @ViewBuilder
    private func tidySection(_ scan: DuplicateCatalogScan, family: Family) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(DuplicateCatalogCopy.text(DuplicateCatalogCopy.titleKey))
                .parentFont(.doodleHandwrite(17))
                .parentInk()
                .fixedSize(horizontal: false, vertical: true)
            Text(DuplicateCatalogCopy.format(DuplicateCatalogCopy.explanationKey, scan.templateGroups.count,
                                             scan.rewardGroups.count, scan.duplicateAssignmentCount))
                .parentFont(.doodleBody(13))
                .parentInkSoft()
                .fixedSize(horizontal: false, vertical: true)
            groupList(DuplicateCatalogCopy.templatesHeaderKey, scan.templateGroups)
            groupList(DuplicateCatalogCopy.rewardsHeaderKey, scan.rewardGroups)
            Button {
                showPIN = true
            } label: {
                Label(DuplicateCatalogCopy.text(DuplicateCatalogCopy.tidyKey), systemImage: "arrow.triangle.merge")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.doodle(.primary, fullWidth: true))
            .sheet(isPresented: $showPIN) {
                ParentPINGateSheet(
                    family: family,
                    subtitle: DuplicateCatalogCopy.text(DuplicateCatalogCopy.pinPromptKey),
                    onVerified: {},
                    onVerifiedProof: { proof in runTidy(proof: proof) }
                )
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle(background: theme.cream)
        .doodleShadowOffsetPadding()
    }

    @ViewBuilder
    private func groupList(_ headerKey: String, _ groups: [DuplicateCatalogScan.Group]) -> some View {
        if !groups.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(DuplicateCatalogCopy.text(headerKey))
                    .parentFont(.doodleHandwrite(15))
                    .parentInk()
                ForEach(groups) { group in
                    Text(DuplicateCatalogCopy.format(DuplicateCatalogCopy.groupLineKey, group.title, group.count))
                        .parentFont(.doodleBody(13))
                        .parentInkSoft()
                }
            }
        }
    }

    /// PIN 通過之後：用當下的主家庭整理 → 同步一輪。
    private func runTidy(proof: ParentPINProof) {
        guard let family = primary else { return }
        do {
            let outcome = try DuplicateCatalogMerge.run(family: family, proof: proof, context: modelContext)
            doneMessage = DuplicateCatalogCopy.format(DuplicateCatalogCopy.doneKey, outcome.templatesMerged,
                                                      outcome.rewardsMerged, outcome.assignmentsRetired)
            CloudKitSyncService.shared.sync(family: family, profiles: allProfiles, context: modelContext)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
