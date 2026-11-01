import SwiftUI
import SwiftData

/// WP2（稽核 snapshot A3／destructive A5／mirror A6）：家長總覽上的「另一台裝置刪除了『X』」卡。
///
/// 家庭快照 merge 判定這個小孩被另一台刪除時不再當場刪（會 cascade 帶走這台上的日記錄音與
/// 照片），改放進 `PendingChildDeletions`：這台先隱藏、不上傳，由這台的家長決定——
/// 先匯出日記備份、刪除（跟設定頁刪小孩同一條路），或保留（這台同步上傳後其他裝置跟著恢復）。
/// 口吻中性：只說「另一台裝置」，不說是哪位家長。
/// 第四輪審查（體驗 should）：「保留」不承諾一定恢復到其他裝置——_icloud＝Create 時不同 Apple ID 的
/// 成員上傳不了（只能單向同步），只有這台上傳成功後其他裝置才會恢復。
struct PendingChildDeletionCard: View {
    let child: UserProfile
    /// PR7 §5.2：刪除紀錄查得到發起者暱稱時補一行「由 X 發起」；nil 維持中性的「另一台裝置」。
    var initiatorLabel: String? = nil

    @Environment(\.modelContext) private var modelContext
    @Environment(\.doodleTheme) private var theme
    @Query private var families: [Family]
    @Query private var allProfiles: [UserProfile]

    @State private var confirmDelete = false
    @State private var confirmKeep = false
    @State private var errorMessage: String?

    var body: some View {
        let name = child.name
        let diaryCount = child.diaryEntries?.count ?? 0
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                AvatarView(name: name, iconName: child.avatarName, size: 40, showLabel: false, imageData: child.avatarImageData)
                VStack(alignment: .leading, spacing: 2) {
                    Text("另一台裝置刪除了「\(name)」")
                        .parentFont(.doodleHandwrite(17))
                        .parentInk()
                        .fixedSize(horizontal: false, vertical: true)
                    // PR7 §5.2：查得到發起者（成員名單暱稱）就補一行；查不到維持中性。
                    if let initiatorLabel {
                        Text("由 \(initiatorLabel) 發起")
                            .parentFont(.doodleBody(12))
                            .parentInkSoft()
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text("這台先把「\(name)」隱藏起來，等你決定。")
                        .parentFont(.doodleBody(13))
                        .parentInkSoft()
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }

            Text("刪除的話，這台上「\(name)」的日記（含錄音與照片）與成長紀錄也會一起刪除；保留的話，「\(name)」會回到這台的畫面，這台同步上傳後，其他裝置也會跟著恢復。")
                .parentFont(.doodleBody(14))
                .parentInk()
                .fixedSize(horizontal: false, vertical: true)

            if diaryCount > 0 {
                NavigationLink {
                    DiaryExportView(preselectedChildID: child.id)
                } label: {
                    Label("先匯出日記備份", systemImage: "book.closed.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.doodle(.primary, fullWidth: true))
            }

            Button {
                confirmKeep = true
            } label: {
                Label("保留", systemImage: "arrow.uturn.backward")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.doodle(.ghost, fullWidth: true))

            Button(role: .destructive) {
                confirmDelete = true
            } label: {
                Label("刪除", systemImage: "trash")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.doodle(.danger, fullWidth: true))
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle(background: theme.cream)
        .doodleShadowOffsetPadding()
        .alert("刪除「\(name)」？", isPresented: $confirmDelete) {
            Button("取消", role: .cancel) {}
            Button("刪除", role: .destructive) { delete() }
        } message: {
            Text("這台裝置上「\(name)」的任務、成長紀錄與日記（含錄音與照片）會一起刪除，無法復原。")
        }
        .alert("保留「\(name)」？", isPresented: $confirmKeep) {
            Button("取消", role: .cancel) {}
            Button("保留") { keep() }
        } message: {
            Text("「\(name)」會回到這台的畫面；這台同步上傳後，家裡的其他裝置也會跟著恢復。")
        }
        .alert("儲存失敗", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("好", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func delete() {
        do {
            try PendingChildDeletionDecision.confirmDelete(child, family: families.primary, context: modelContext)
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        syncFamily()
    }

    private func keep() {
        do {
            try PendingChildDeletionDecision.keep(child, family: families.primary, context: modelContext)
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        syncFamily()
    }

    private func syncFamily() {
        if let family = families.primary {
            CloudKitSyncService.shared.sync(family: family, profiles: allProfiles, context: modelContext)
        }
    }
}
