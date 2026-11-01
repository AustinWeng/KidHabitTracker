import SwiftData
import SwiftUI

// MARK: - 1.17.1 家長校正星星（「編輯小孩 → 星星校正」）
//
// 回報：1.17 成員裝置啟用雙向同步後星星變少，家長想手動加回去卻「最多只能加 5 點」——App 根本沒有
// 「家長直接調整星星」的入口，唯一上限 5 的加星控制是「每日完成獎勵 → 額外獎勵星數」。
//
// 流程：「校正星星」→ 家長 PIN（`ParentPINGateSheet`）→ 輸入**目標星數**（0–9999）→［套用］。
// 差額走 `PointsService.adjustStars`（`adj:` 事件；成員裝置是待套用事件、建立者是自己的事件、
// 1.16 路線直接改值），存檔成功才 commit，接著立即同步。
//
// 版面只用 EditChildView 既有的元件（`DoodleFormCard`／`parentFont`／`parentInk`／`doodleFieldBox`／
// `DoodleToolbarTextButton`），所以兩種家長介面風格（塗鴉／經典簡約）與四種視覺風格都沿用同一套分支。

/// EditChildView 的「星星校正」一節：目前星數 ＋ 說明 ＋［校正星星］。
struct ChildStarCorrectionSection: View {
    let currentStars: Int
    let onCorrect: () -> Void

    @Environment(\.doodleTheme) private var theme

    var body: some View {
        Section {
            DoodleFormCard(title: String(localized: "星星校正")) {
                HStack {
                    Text("目前星星")
                        .parentFont(.doodleHandwrite(16))
                        .parentInk()
                    Spacer()
                    Label {
                        Text("\(currentStars) 顆")
                            .parentFont(.doodleDisplay(18))
                            .parentInk()
                    } icon: {
                        Image(systemName: "star.fill")
                            .foregroundStyle(theme.starIcon)
                            .accessibilityHidden(true)
                    }
                }
                .accessibilityElement(children: .combine)
                Text("星星數不對時（例如同步之後變少了），家長可以直接改成正確的數字。差額會記成一筆調整，同步給全家。")
                    .parentFont(.doodleBody(13))
                    .parentInkSoft()
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    onCorrect()
                } label: {
                    Label("校正星星", systemImage: "star.circle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.doodle(.ghost, fullWidth: true))
            }
            .doodleListRow()
        }
    }
}

/// 校正流程的兩步：先 PIN、再輸入目標星數。
enum StarCorrectionStep: String, Identifiable {
    case pin
    case correct
    var id: String { rawValue }
}

extension View {
    /// 把「PIN → 校正」兩步掛在呼叫端（EditChildView）。PIN 通過後等 PIN sheet 收起再開第二步
    /// （和設定頁刪除流程同一個 0.35 秒延遲，SwiftUI 才不會吞掉轉場中的呈現）。
    func childStarCorrectionFlow(child: UserProfile, family: Family?,
                                 step: Binding<StarCorrectionStep?>) -> some View {
        sheet(item: step) { current in
            switch current {
            case .pin:
                if let family {
                    ParentPINGateSheet(
                        family: family,
                        subtitle: String(localized: "校正星星會改動小孩的星星，請輸入家長 PIN。")
                    ) {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                            step.wrappedValue = .correct
                        }
                    }
                }
            case .correct:
                StarCorrectionSheet(child: child)
            }
        }
    }
}

/// 輸入目標星數（0–9999）→ 即時顯示「37 → 42（+5）」→［套用］。
struct StarCorrectionSheet: View {
    let child: UserProfile

    @Environment(\.doodleTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query private var allProfiles: [UserProfile]
    /// 1.17.4（P2-5）：同步一律對主家庭（合併前小孩列可能在非主家庭那一份，對它整輪同步會把 canonical
    /// 合併進去、多長出一份小孩）。
    @Query private var families: [Family]

    @State private var target = 0
    @State private var didLoad = false
    /// 套用中：按鈕停用防連點（`adj:` 每次一個新 id，沒有冪等性——按兩次就是加兩次）。
    @State private var isApplying = false
    @State private var errorMessage: String?

    static let maximumStars = 9999

    private var current: Int { child.currentStars }
    private var delta: Int { target - current }
    /// 1.17.1 第二輪（F5）：累積星星跟著對稱調整（`PointsService.correctedDeltas`，和套用同一個函式）。
    private var newTotal: Int {
        child.totalStarsEarned
            + PointsService.correctedDeltas(currentStars: current, totalStarsEarned: child.totalStarsEarned,
                                            dCur: delta).tot
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DoodleFormCard(title: String(localized: "目標星數")) {
                        HStack(spacing: 10) {
                            Text(child.name)
                                .parentFont(.doodleHandwrite(16))
                                .parentInk()
                            Spacer()
                            TextField("星星數", value: $target, format: .number)
                                .keyboardType(.numberPad)
                                .multilineTextAlignment(.trailing)
                                .parentFont(.doodleDisplay(18))
                                .parentInk()
                                .frame(maxWidth: 96)
                                .doodleFieldBox(fill: theme.paper)
                        }
                        Stepper(value: $target, in: 0...Self.maximumStars) {
                            Text("微調 (±1)")
                                .parentFont(.doodleHandwrite(15))
                                .parentInk()
                        }
                        Text("\(current) → \(target)（\(UnexplainedStarCard.signedDelta(delta))）")
                            .parentFont(.doodleTitle(17))
                            .parentInk()
                            .accessibilityIdentifier("starCorrectionPreview")
                        if delta != 0 {
                            Text("累積星星會變成 \(newTotal)（等級：\(child.levelName(forTotal: newTotal))）")
                                .parentFont(.doodleBody(14))
                                .parentInk()
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("starCorrectionTotalPreview")
                        }
                        if delta < 0 {
                            Text("往下校正時累積星星也會一起減少，等級可能下降。")
                                .parentFont(.doodleBody(13))
                                .foregroundStyle(theme.orangeText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Text("差額會記成一筆星星調整，同步給全家。累積星星（決定等級）會跟著同樣增減。")
                            .parentFont(.doodleBody(13))
                            .parentInkSoft()
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .doodleListRow()
                }
            }
            .scrollContentBackground(.hidden)
            .background { DoodlePaperBackground() }
            .navigationTitle("校正星星")
            .navigationBarTitleDisplayMode(.inline)
            .parentToolbarBackground()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    DoodleToolbarTextButton(text: String(localized: "取消")) { dismiss() }
                }
                ToolbarItem(placement: .principal) {
                    Text("校正星星")
                        .parentFont(.doodleTitle(20))
                        .parentInk()
                }
                ToolbarItem(placement: .confirmationAction) {
                    DoodleToolbarTextButton(text: String(localized: "套用"), fill: theme.gold) { apply() }
                        .disabled(isApplying || delta == 0)
                }
            }
            .parentTint()
            .onAppear {
                guard !didLoad else { return }
                didLoad = true
                target = current
            }
            .onChange(of: target) { _, value in
                // TextField 打得出範圍外的數字：夾回 0–9999（Stepper 本身已經有範圍）。
                let clamped = min(max(0, value), Self.maximumStars)
                if clamped != value { target = clamped }
            }
            .alert("儲存失敗", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("確定", role: .cancel) { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    /// 記事件 → 改值（`adjustStars`）→ 存檔 → commit → 同步。任何一步失敗：丟掉這次交易、回捲、顯示錯誤。
    private func apply() {
        guard !isApplying else { return }
        let dCur = delta
        guard dCur != 0 else { return }
        isApplying = true
        // 1.17.1 第二輪（F5）：累積星星和目前星星對稱（dTot 預設＝dCur，夾法見 `correctedDeltas`）。
        guard PointsService.adjustStars(child: child, dCur: dCur) else {
            StarEventRecorder.shared.discard()
            modelContext.rollback()
            errorMessage = StarEventRecorder.shared.lastFailure ?? StarEventRecorder.failureMessage
            isApplying = false
            return
        }
        do {
            try modelContext.save()
            StarEventRecorder.shared.commit()
        } catch {
            StarEventRecorder.shared.discard()
            modelContext.rollback()
            errorMessage = String(localized: "星星校正沒有存成功，星星沒有變動，請再試一次。")
            isApplying = false
            return
        }
        if let family = families.primary {
            CloudKitSyncService.shared.sync(family: family, profiles: allProfiles, context: modelContext)
        }
        dismiss()
    }
}
