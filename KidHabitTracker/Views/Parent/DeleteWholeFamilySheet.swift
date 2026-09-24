import SwiftUI

/// 1.16 家庭刪除修正（R2）：「刪除整個家庭」的最後一道確認——說清楚影響範圍，並要求
/// 輸入家庭代碼。只有 creator 與 unknown（舊版升上來）角色看得到入口；unknown 另外
/// 顯示「只有建立家庭的裝置才該用」的強烈提醒。
struct DeleteWholeFamilySheet: View {
    let familyCode: String
    /// false＝角色 unknown：加上「如果你是之後加入的，請改用離開家庭」的提醒。
    let isVerifiedCreator: Bool
    /// 1.17 §3.6（PR7 驗收建議 9）：這台正走雙向同步的建立者路線——多一句「其他家長的裝置會刪除
    /// 他們留在雲端的同步資料」。開關關閉時永遠 false，這一頁與 1.16 一字不差。
    var twoWaySyncActive: Bool = false
    let onConfirm: () -> Void

    @Environment(\.doodleTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    /// 1.17 第 5 批：B／C 的警告框與家庭代碼框改 §1 danger 色組與輸入框樣式，
    /// 拿掉墨框（§3、§5.2）；經典簡約兩條路（1.8 原生、1.16 手繪 A）不動。
    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens
    @State private var typedCode = ""

    private var isStyled: Bool { parentStyle != .classic && !visualStyle.isLegacyLook }

    private var codeMatches: Bool {
        FamilyDeletionPolicy.confirmationCodeMatches(typed: typedCode, familyCode: familyCode)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack {
                        Spacer()
                        DoodleIconBadge(
                            systemName: "trash.fill",
                            // B／C：§1 danger 按鈕色組（淡粉底＋深紅圖示）。
                            tint: isStyled ? tokens.dangerText : theme.ink,
                            fill: isStyled ? tokens.dangerFill : theme.red.opacity(0.65),
                            size: 70
                        )
                        Spacer()
                    }
                    .padding(.top, 8)

                    Text("刪除整個家庭")
                        .parentFont(.doodleTitle(24))
                        .parentInk()
                        .frame(maxWidth: .infinity)

                    // 最不可逆的動作要點名孩子的日記錄音、照片與旅行照片，並引導先備份
                    //（比照刪除單一小孩的 alert）。WP1：其他家長的裝置不再自動清空——它們會
                    // 看到「這個家庭已被刪除」頁、自己決定；同 Apple ID 的裝置仍經鏡射一起清除。
                    Text("雲端上的家庭資料與這台裝置的資料（包含孩子的日記錄音、照片與旅行照片）都會被清除，而且無法復原；使用同一個 Apple ID 的其他裝置也會一起清除。建議先到「日記備份」匯出。")
                        .parentFont(.doodleBody(15))
                        .parentInk()
                        .fixedSize(horizontal: false, vertical: true)

                    // 共享旅行照片可能存在另一位家長的 iCloud（旅行共享 owner 不一定是這台）；
                    // WP1 起由遠端觸發的流程一律不刪旅行共享 zone。
                    // 第四輪審查（體驗 nit）：App Store 1.13 的裝置看到刪除標記仍會直接清除，不能說每台都能選。
                    Text("其他家長已更新到最新版的裝置會看到「這個家庭已被刪除」，由他們決定保留或清除那台裝置上的資料（還在用舊版的裝置可能會直接清除）；存在另一位家長 iCloud 的共享旅行照片，也由對方自行處理。")
                        .parentFont(.doodleBody(13))
                        .parentInkSoft(0.9)
                        .fixedSize(horizontal: false, vertical: true)

                    // 1.17 §3.6：成員記錄只有成員自己刪得掉（`_creator`＝Write），建立者照實說明。
                    if twoWaySyncActive {
                        Text("其他家長手機上的點點任務下次開啟時，會刪除他們留在雲端的同步資料。")
                            .parentFont(.doodleBody(13))
                            .parentInkSoft(0.9)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if !isVerifiedCreator {
                        // 強烈提醒：深色字＋紅底框（appDanger 是粉紅卡片色，拿來當字色對比不夠）。
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.title3)
                                .parentInk()
                                .accessibilityHidden(true)
                            Text("這個功能只給建立家庭的裝置使用。如果這個家庭是其他家長建立、你是之後用家庭代碼加入的，請改用「離開家庭並清除這台裝置」，家人的資料就不會受影響。")
                                .parentFont(.doodleHandwrite(15))
                                .parentInk()
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .modifier(DeleteWarningBoxStyle(isStyled: isStyled))
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("請輸入下面的家庭代碼確認：")
                            .parentFont(.doodleHandwrite(16))
                            .parentInk()
                        // 代碼用等寬字另外顯示：手寫字型裡 L／I、D／O 不好分辨。
                        Text(familyCode)
                            .font(.system(.title3, design: .monospaced).weight(.semibold))
                            .parentInk()
                            .textSelection(.enabled)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .modifier(FamilyCodeBoxStyle(isStyled: isStyled))
                            .accessibilityLabel(Text(familyCode.map(String.init).joined(separator: " ")))
                        TextField("家庭代碼", text: $typedCode)
                            .font(.system(.body, design: .monospaced))
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            .doodleFieldBox(fill: theme.paper)
                            .accessibilityIdentifier("deleteWholeFamilyCodeField")
                    }
                    // B 的輸入框是天空藍底，直接放在天空藍頁面上會看不見：B／C 把這一段
                    // 收進白卡（同 DoodleFormCard）。經典簡約兩條路不包。
                    .modifier(DeleteCodeSectionStyle(isStyled: isStyled))

                    Button(role: .destructive) {
                        onConfirm()
                        dismiss()
                    } label: {
                        Text("刪除整個家庭")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.doodle(.danger, fullWidth: true))
                    .disabled(!codeMatches)
                    .accessibilityIdentifier("deleteWholeFamilyConfirmButton")
                }
                .padding(24)
            }
            .background { DoodlePaperBackground() }
            .navigationBarTitleDisplayMode(.inline)
            .parentToolbarBackground()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    DoodleToolbarTextButton(text: String(localized: "取消")) { dismiss() }
                }
            }
        }
    }
}

/// 「只給建立家庭的裝置使用」強烈提醒框。B／C：§1 danger 色組的卡（B `#FFE0EC`＋白邊＋柔影、
/// C `#FFEDF1`＋1.5pt `#FFD0DA`），字仍是墨色；經典簡約兩條路是 1.16 的紅底＋墨框。
private struct DeleteWarningBoxStyle: ViewModifier {
    let isStyled: Bool

    @Environment(\.doodleTheme) private var theme
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    func body(content: Content) -> some View {
        if isStyled {
            content.doodleCardStyle(
                background: tokens.dangerFill,
                cornerRadius: tokens.tileRadius,
                border: visualStyle == .candy ? nil : tokens.dangerBorder
            )
        } else {
            content
                .background(theme.red.opacity(0.45), in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(theme.ink, lineWidth: 2))
        }
    }
}

/// B／C：家庭代碼那一段放進白卡（B 白卡＋白邊＋藍柔影、C 白卡＋1.5pt 邊）。
private struct DeleteCodeSectionStyle: ViewModifier {
    let isStyled: Bool

    func body(content: Content) -> some View {
        if isStyled {
            content
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .doodleCardStyle()
        } else {
            content
        }
    }
}

/// 家庭代碼的顯示框：B／C 用輸入框同一組底色（B 天空藍無框、C 暖灰＋1.5pt 邊，§3 doodleFieldBox），
/// 讓「照著打」的對應一眼看得出來；經典簡約兩條路是 1.16 的奶油底＋淡墨框。
private struct FamilyCodeBoxStyle: ViewModifier {
    let isStyled: Bool

    @Environment(\.doodleTheme) private var theme
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    func body(content: Content) -> some View {
        if isStyled {
            let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
            content
                .background(shape.fill(visualStyle == .candy ? tokens.bg : tokens.warmGray))
                .overlay(shape.strokeBorder(visualStyle == .candy ? Color.clear : tokens.cardBorder, lineWidth: 1.5))
        } else {
            content
                .background(theme.cream, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(theme.ink.opacity(0.4), lineWidth: 1))
        }
    }
}
