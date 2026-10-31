import SwiftUI

/// 1.17「關於家庭同步資料」——F14 與 F23 的隱私照實說明頁（SYNC_PR7_DESIGN.md §5）。
///
/// 靜態文字，無守門疑慮，但只從 1.17 的介面連入：「家庭成員」頁 footer 與
/// §6 啟用畫面 footer。開關關閉時那兩個入口都不存在，這一頁自然到不了。
///
/// 文案鐵則（照實寫，不粉飾）：
/// - F14：成員送出的修改在合併前未加密，知道家庭代碼、登入 iCloud 就讀得到。
/// - F23：被刪小孩的三個星星數字會留在家庭記錄（決定前＋刪除後最多 30 天），只有數字沒有名字。
/// - §5.3：被刪項目完整內容只在偵測那台，不上雲，30 天清除。
struct FamilySyncPrivacyView: View {

    @Environment(\.doodleTheme) private var theme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                section(title: String(localized: "存放位置"), lines: [
                    String(localized: "家庭共同資料與成員送出的修改，存放在 Apple iCloud 的公開資料庫。"),
                ])
                section(title: String(localized: "誰看得到"), lines: [
                    // F14 照實寫：合併前未加密、知道代碼就讀得到。
                    String(localized: "成員送出的修改在合併前，以未加密的家庭資料格式存放；知道家庭代碼、且登入 iCloud 的人可以讀取。"),
                    String(localized: "合併完成後，成員記錄會縮成極小的狀態記錄。"),
                    String(localized: "成員的暱稱由成員自己填寫，會和修改一起存放在雲端。"),
                    // §1.4-1：vaultDeviceName 進 _world 可讀的刪除紀錄，照實寫。實測前必修 B：寫的是家長在
                    // 「這台裝置的名稱」自己取的名字，沒取就不寫；不寫真實裝置名。
                    String(localized: "刪除紀錄會包含你替存有完整資料的那台裝置取的名字（「這台裝置的名稱」，沒取就不寫），方便你找到那台裝置；不會寫入裝置本身的名稱或 Apple ID 名稱。"),
                ])
                section(title: String(localized: "刪除與保留"), lines: [
                    // §3.5 照實寫（PR7 驗收必修 2）：重試在 App 冷啟動與每次回前景（不需要還在家庭裡），
                    // 佇列保留 180 天（`PendingMemberRecordCleanup.retentionDays`）；沒登入 iCloud 時
                    // 刪不了也不會排進重試（問不到自己是誰，記錄名字猜不出來）。
                    // 1.17.3（審查 P2-1）：同一個 Apple ID 還有別台在同步時只摘這台的代號、清掉 dataJSON，記錄不刪
                    // （`MemberRecordPlanner.departure`）。
                    String(localized: "離開家庭或清除這台裝置時，會刪除自己留在雲端的同步資料；同一個 Apple ID 還有其他裝置在同步時，只移除這台的紀錄並清掉家庭資料內容，記錄留給那幾台繼續使用。當下離線刪不掉的，之後每次開啟或回到 App 都會再試，最多 180 天（需要登入 iCloud）。"),
                    // F14 緩解：30 天久未同步標記。
                    String(localized: "30 天沒有更新的成員記錄會標成「久未同步」，由建立者決定是否移除。"),
                    // F23（Austin 2026-09-22 接受＋09-23 範圍延長到刪除後 30 天）。
                    String(localized: "被刪除、等待家長決定的小孩，他的三個星星數字（目前星星、累積星星、更新時間）會留在家庭記錄上，直到家長決定；按「刪除」後最多再保留 30 天，讓 30 天內的復原不會從 0 顆重新開始。這份暫存只有數字、沒有名字。"),
                    // §5.3 隱私取捨：完整內容不上雲。
                    String(localized: "被刪項目的完整內容只存在偵測到刪除的那台裝置，不上傳雲端，30 天後自動清除；雲端只留種類、標題、時間與暱稱的摘要。"),
                ])

                Text("想進一步了解，請見 App 的隱私權政策。")
                    .parentFont(.doodleBody(12))
                    .parentInkSoft()
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
            }
            .padding(20)
        }
        .background { DoodlePaperBackground() }
        .navigationTitle("關於家庭同步資料")
        .navigationBarTitleDisplayMode(.inline)
        .parentToolbarBackground()
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text("關於家庭同步資料")
                    .parentFont(.doodleTitle(20))
                    .parentInk()
            }
        }
        .parentTint()
    }

    private func section(title: String, lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .parentFont(.doodleTitle(16))
                .parentInk()
            ForEach(lines, id: \.self) { line in
                Text(line)
                    .parentFont(.doodleBody(13))
                    .parentInkSoft()
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle(background: theme.paper)
        .doodleShadowOffsetPadding()
        .accessibilityElement(children: .combine)
    }
}
