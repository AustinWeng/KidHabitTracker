import SwiftUI
import SwiftData

/// WP1 item 1：偵測到這個家庭在雲端已被刪除時擋住畫面的那一頁。**App 不會自動清除任何
/// 資料**（以前會無聲清空本機，再經鏡射傳到同 Apple ID 的其他裝置）；這一頁讓使用者選：
///
///   ① 先匯出備份：家庭資料 JSON（和設定頁「匯出家庭資料」同一份）＋「日記備份」入口
///      （孩子的日記錄音與照片不在家庭資料裡）。
///   ② 保留這台的資料並離開這個家庭：只清家庭代碼與角色、停止家庭快照同步，本機資料留著；
///      之後設定頁出現「家庭代碼遺失」卡（輸入原本的代碼或建立新的）。
///   ③ 清除這台裝置的資料：和設定頁「離開家庭並清除這台裝置」同一條路——關同步、重新開啟後
///      在開資料庫前刪檔，不經鏡射傳到別的裝置（DeviceLocalWipe）。
///
/// 這段期間家庭快照同步與旅行引擎一律停手（FamilySyncGate）；回前景重新查到家庭又回來了
/// （建立者恢復、標記撤回），ContentView 會自動拿掉這一頁。
struct FamilyDeletedView: View {
    let notice: FamilyDeletedNotice

    @Environment(AppState.self) private var appState
    @Environment(\.doodleTheme) private var theme
    @Query private var families: [Family]
    @Query private var allProfiles: [UserProfile]

    @State private var exportData: Data?
    @State private var showExporter = false
    @State private var exportError: String?
    @State private var showDiaryExport = false
    @State private var confirmLeave = false
    @State private var confirmClear = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    Spacer()
                    DoodleIconBadge(
                        systemName: "exclamationmark.icloud.fill",
                        tint: theme.ink,
                        fill: theme.red.opacity(0.45),
                        size: 70
                    )
                    Spacer()
                }
                .padding(.top, 24)

                Text(notice.title)
                    .font(.title2.bold())
                    .frame(maxWidth: .infinity)
                    .multilineTextAlignment(.center)

                ForEach(notice.paragraphs, id: \.self) { paragraph in
                    Text(paragraph)
                        .font(.body)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if !notice.code.isEmpty {
                    HStack(spacing: 8) {
                        Text("原本的家庭代碼：")
                            .font(.subheadline)
                        // 等寬字：之後要在設定頁輸入原本的代碼時看得清楚（L／I、D／O）。
                        Text(notice.code)
                            .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                            .textSelection(.enabled)
                            .accessibilityLabel(Text(notice.code.map(String.init).joined(separator: " ")))
                    }
                }

                backupCard
                keepCard
                clearCard
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 24)
            .padding(.bottom, 32)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .background(Color.appBackground.ignoresSafeArea())
        .fileExporter(
            isPresented: $showExporter,
            document: exportData.map { FamilyExportDocument(data: $0) },
            contentType: .json,
            defaultFilename: String(localized: "點點任務匯出")
        ) { _ in
            exportData = nil
        }
        .sheet(isPresented: $showDiaryExport) {
            NavigationStack {
                DiaryExportView()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("完成") { showDiaryExport = false }
                        }
                    }
            }
        }
        .alert("無法匯出", isPresented: Binding(
            get: { exportError != nil },
            set: { if !$0 { exportError = nil } }
        )) {
            Button("好", role: .cancel) { exportError = nil }
        } message: {
            Text(exportError ?? "")
        }
        .alert("保留這台的資料並離開這個家庭？", isPresented: $confirmLeave) {
            Button("取消", role: .cancel) {}
            Button("離開家庭") { keepDataAndLeave() }
        } message: {
            Text("這台裝置上的資料會留著，但不再和其他家人同步。之後可以在「設定」輸入原本的家庭代碼，或建立新的家庭代碼。")
        }
        .alert("清除這台裝置的資料？", isPresented: $confirmClear) {
            Button("取消", role: .cancel) {}
            Button("關閉同步並清除", role: .destructive) { clearThisDevice() }
        } message: {
            Text("這台會先關閉 iCloud 同步，再清除這台裝置上的資料（包含孩子的日記錄音、照片與旅行照片），完成後需要重新開啟 App。其他裝置不受影響。清除後無法復原，建議先匯出備份。")
        }
    }

    // MARK: - Cards

    private var backupCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("先匯出備份（建議）")
                .font(.headline)
            Button {
                exportFamilyData()
            } label: {
                Label("匯出家庭資料", systemImage: "square.and.arrow.up")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.doodle(.primary, fullWidth: true))
            .disabled(families.isEmpty)

            Button {
                showDiaryExport = true
            } label: {
                Label("日記備份", systemImage: "book.closed.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.doodle(.ghost, fullWidth: true))

            Text("孩子的日記錄音與照片不在家庭資料裡，請用「日記備份」另外匯出。")
                .font(.footnote)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.appPrimary.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
    }

    private var keepCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                confirmLeave = true
            } label: {
                Label("保留這台的資料並離開這個家庭", systemImage: "tray.and.arrow.down")
                    .frame(maxWidth: .infinity)
            }
            // 不破壞資料的選項用紙色，和下方紅色的「清除」拉開（截圖驗證時兩顆太像）。
            .buttonStyle(.doodle(.ghost, fullWidth: true))

            Text("資料會留在這台裝置，但不再和其他家人同步。")
                .font(.footnote)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var clearCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(role: .destructive) {
                confirmClear = true
            } label: {
                Label("清除這台裝置的資料", systemImage: "iphone.slash")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.doodle(.danger, fullWidth: true))

            Text("只清除這台裝置，完成後需要重新開啟 App；其他裝置不受影響。")
                .font(.footnote)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Actions

    private func exportFamilyData() {
        guard let family = families.first,
              let data = SettingsView.familyExportData(family: family, profiles: allProfiles) else {
            exportError = String(localized: "這台裝置上沒有可以匯出的家庭資料。")
            return
        }
        exportData = data
        showExporter = true
    }

    /// ②：只改 UserDefaults（FamilyDetach），不刪任何一列、不碰雲端。旅行引擎只作廢本機
    /// state，**不刪**任何共享 zone（由遠端觸發的流程一律不刪 zone）。
    private func keepDataAndLeave() {
        FamilyDetach.keepDataAndLeave()
        TravelShareIntro.hasShown = false
        Task { await TravelShareEngine.shared.resetState() }
        appState.logout()
    }

    /// ③：和設定頁的「離開家庭並清除這台裝置」同一條路（重新開啟後刪檔、不經鏡射）。
    private func clearThisDevice() {
        DeviceLocalWipe.armClearingLocalState()
        appState.logout()
    }
}
