import SwiftUI
import SwiftData

// MARK: - Shared summary maths (1.13 #3)

/// 週／月摘要與總覽「本週概況」共用的統計口徑。
///
/// 三個畫面以前各算各的：總覽只走 child.assignments→instances（漏掉掛在
/// UserProfile.makeupInstances 的補救任務）；小孩端明細用
/// assignment?.assignedTo 篩選（補救任務的 assignment 是 nil，被排除；家長端
/// 反而全收）；時間窗也是一個用 Date()-7 天、一個用今天 00:00-7 天。現在統一：
/// - 歸屬用 `TaskInstance.owningChild`（一般任務與補救任務都認得）。
/// - 「本週」＝今天 00:00 往前 7 天起（沿用明細頁既有口徑，總覽改用同一起點）。
/// - 月份區間左閉右開（沿用月曆紀錄頁）。
enum ActivitySummary {
    /// 「本週」往回看的天數，從今天 00:00 起算（所以含今天共 8 個日曆日）。
    static let weekLookbackDays = 7

    static func weekStart(now: Date = Date(), calendar: Calendar = .current) -> Date {
        let today = calendar.startOfDay(for: now)
        return calendar.date(byAdding: .day, value: -weekLookbackDays, to: today) ?? today
    }

    /// 含 `anchor` 的那個月：[start, end)。
    static func monthRange(containing anchor: Date, calendar: Calendar = .current) -> (start: Date, end: Date) {
        let start = calendar.startOfMonth(for: anchor)
        let end = calendar.date(byAdding: .month, value: 1, to: start) ?? start
        return (start, end)
    }

    /// 已通過的任務：reviewedAt 落在 [start, end) 內（end 為 nil 時不設上限）；
    /// `child` 為 nil 時不篩小孩。
    static func approvedTasks(
        in instances: [TaskInstance],
        from start: Date,
        before end: Date? = nil,
        child: UserProfile? = nil
    ) -> [TaskInstance] {
        instances.filter { instance in
            guard instance.status == .approved,
                  let reviewedAt = instance.reviewedAt,
                  reviewedAt >= start,
                  end.map({ reviewedAt < $0 }) ?? true
            else { return false }
            return matches(instance.owningChild, filter: child)
        }
    }

    /// 已批准的兌換：requestedAt 落在 [start, end) 內。
    static func approvedRedemptions(
        in redemptions: [RewardRedemption],
        from start: Date,
        before end: Date? = nil,
        child: UserProfile? = nil
    ) -> [RewardRedemption] {
        redemptions.filter { redemption in
            guard redemption.status == .approved,
                  redemption.requestedAt >= start,
                  end.map({ redemption.requestedAt < $0 }) ?? true
            else { return false }
            return matches(redemption.redeemedBy, filter: child)
        }
    }

    private static func matches(_ profile: UserProfile?, filter: UserProfile?) -> Bool {
        guard let filter else { return true }
        return profile?.id == filter.id
    }
}

/// Lists this week's approved tasks and redeemed rewards.
/// Pass `childFilter = nil` from parent-side to see everyone; pass a specific
/// child from child-side to scope to that child only.
struct WeeklySummaryView: View {
    let childFilter: UserProfile?

    @Query(sort: \TaskInstance.reviewedAt, order: .reverse)
    private var allTaskInstances: [TaskInstance]

    @Query(sort: \RewardRedemption.requestedAt, order: .reverse)
    private var allRedemptions: [RewardRedemption]

    /// 1.17 第 5 批：B／C 把系統清單＋系統白卡換成兩種風格（背景、卡片、字型）；
    /// 經典簡約的家長（1.8 原生）與 1.16 手繪 A 維持系統清單原樣。
    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    private var isStyled: Bool { parentStyle != .classic && !visualStyle.isLegacyLook }

    private var weekStart: Date {
        ActivitySummary.weekStart()
    }

    private var approvedTasks: [TaskInstance] {
        ActivitySummary.approvedTasks(in: allTaskInstances, from: weekStart, child: childFilter)
    }

    private var redemptions: [RewardRedemption] {
        ActivitySummary.approvedRedemptions(in: allRedemptions, from: weekStart, child: childFilter)
    }

    var body: some View {
        if isStyled {
            styledBody
        } else {
            legacyBody
        }
    }

    // MARK: 1.17 B／C

    private var styledBody: some View {
        List {
            Section {
                HStack(spacing: 12) {
                    SummaryStatTile(
                        label: String(localized: "完成任務"),
                        value: approvedTasks.count,
                        icon: "checkmark.circle.fill",
                        kind: .tasks
                    )
                    SummaryStatTile(
                        label: String(localized: "兌換獎勵"),
                        value: redemptions.count,
                        icon: "gift.fill",
                        kind: .rewards
                    )
                }
                .doodleListRow()
            }

            if !approvedTasks.isEmpty {
                Section {
                    ForEach(approvedTasks, id: \.id) { task in
                        CompletedTaskRow(task: task, showChildName: childFilter == nil)
                            .summaryCardRow()
                    }
                } header: {
                    DoodleSectionHeader(text: String(localized: "完成的任務"))
                }
            }

            if !redemptions.isEmpty {
                Section {
                    ForEach(redemptions, id: \.id) { redemption in
                        RedemptionHistoryRow(
                            redemption: redemption,
                            showChildName: childFilter == nil
                        )
                        .summaryCardRow()
                    }
                } header: {
                    DoodleSectionHeader(text: String(localized: "兌換過的獎勵"))
                }
            }

            if approvedTasks.isEmpty && redemptions.isEmpty {
                Section {
                    SummaryEmptyNote(text: String(localized: "本週還沒有活動紀錄"))
                        .doodleListRow()
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background { StyleBackdrop(band: childFilter == nil ? .parent : .hero) }
        .navigationTitle("本週總覽")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                SummaryNavTitle(text: String(localized: "本週總覽"))
            }
        }
    }

    // MARK: 1.16 原樣

    private var legacyBody: some View {
        List {
            Section {
                HStack(spacing: 16) {
                    statBlock(
                        label: String(localized: "完成任務"),
                        value: "\(approvedTasks.count)",
                        icon: "checkmark.circle.fill",
                        color: .appSuccess
                    )
                    statBlock(
                        label: String(localized: "兌換獎勵"),
                        value: "\(redemptions.count)",
                        icon: "gift.fill",
                        color: .appPrimary
                    )
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
                .padding(.vertical, 4)
            }

            if !approvedTasks.isEmpty {
                Section("完成的任務") {
                    ForEach(approvedTasks, id: \.id) { task in
                        CompletedTaskRow(task: task, showChildName: childFilter == nil)
                    }
                }
            }

            if !redemptions.isEmpty {
                Section("兌換過的獎勵") {
                    ForEach(redemptions, id: \.id) { redemption in
                        RedemptionHistoryRow(
                            redemption: redemption,
                            showChildName: childFilter == nil
                        )
                    }
                }
            }

            if approvedTasks.isEmpty && redemptions.isEmpty {
                Section {
                    Text("本週還沒有活動紀錄")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 24)
                }
                .listRowBackground(Color.clear)
            }
        }
        .listStyle(.insetGrouped)
        .background(Color.appBackground)
        .navigationTitle("本週總覽")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func statBlock(label: String, value: String, icon: String, color: Color) -> some View {
        VStack(spacing: 6) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(color)
            Text(value)
                .font(.title)
                .fontWeight(.bold)
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(Color(.systemBackground))
                .shadow(color: .black.opacity(0.05), radius: 6, y: 3)
        )
    }
}

struct CompletedTaskRow: View {
    let task: TaskInstance
    var showChildName: Bool = true

    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    var body: some View {
        if parentStyle != .classic && !visualStyle.isLegacyLook {
            styledBody
        } else {
            legacyBody
        }
    }

    /// 1.17 B／C：類別淡色圖示圓（§1.1 `categoryTint`／§1.4 `categoryIcon`）、
    /// §2.5 字型、星星改 §1.5 的星星。卡片由呼叫端（`summaryCardRow`）包。
    private var styledBody: some View {
        let candy = visualStyle == .candy
        let icon = tokens.categoryIcon(task.taskCategory)
        return HStack(spacing: 12) {
            Image(storedSymbol: task.taskIcon)
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(icon.icon)
                .frame(width: 38, height: 38)
                .background(Circle().fill(icon.fill))

            VStack(alignment: .leading, spacing: 2) {
                Text(task.taskTitle)
                    .font(.styleTitle(candy ? 16 : 15))
                    .foregroundStyle(tokens.ink)
                HStack(spacing: 6) {
                    if showChildName {
                        Text(task.childName)
                        Text(verbatim: "·")
                    }
                    if let reviewedAt = task.reviewedAt {
                        Text(reviewedAt.relativeString)
                    }
                }
                .font(.styleCaption(candy ? 13 : 12.5))
                .foregroundStyle(tokens.inkSoft)
            }

            Spacer()

            HStack(spacing: 3) {
                StyleStar(size: 14)
                Text("\(task.pointsAwarded)")
                    .font(.styleNumber(16))
                    .foregroundStyle(tokens.ink)
            }
        }
    }

    /// 1.16 原樣（系統清單列）。
    private var legacyBody: some View {
        HStack(spacing: 12) {
            Image(storedSymbol: task.taskIcon)
                .font(.title3)
                .foregroundStyle(Color.forCategoryText(task.taskCategory))
                .frame(width: 36, height: 36)
                .background(
                    Circle().fill(Color.forCategory(task.taskCategory).opacity(0.15))
                )

            VStack(alignment: .leading, spacing: 2) {
                Text(task.taskTitle)
                    .font(.body)
                    .fontWeight(.medium)
                HStack(spacing: 6) {
                    if showChildName {
                        Text(task.childName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("·")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    if let reviewedAt = task.reviewedAt {
                        Text(reviewedAt.relativeString)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Spacer()

            HStack(spacing: 2) {
                Image(systemName: "star.fill")
                    .font(.caption2)
                    .foregroundStyle(Color.starGold)
                Text("\(task.pointsAwarded)")
                    .font(.subheadline)
                    .fontWeight(.semibold)
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - 1.17 第 5 批：週／月總覽與兌換紀錄的 B／C 共用小元件

extension View {
    /// 週／月總覽清單的一張卡（同審核頁的列）：B 白卡＋白邊＋藍柔影、C 白卡＋1.5pt 邊，
    /// 放進 List 列時由 `doodleListRow` 收掉系統外框與分隔線。
    func summaryCardRow() -> some View {
        padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .doodleCardStyle()
            .doodleListRow(vertical: 3)
    }
}

/// 週／月總覽頂端的統計格：B／C 的白卡、圖示圓（完成＝通過色組、兌換＝主題色）、
/// Fredoka 數字（§2.5）。取代 1.16 的系統白卡＋黑色 5% 陰影。
struct SummaryStatTile: View {
    enum Kind { case tasks, rewards }

    let label: String
    let value: Int
    let icon: String
    let kind: Kind

    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    var body: some View {
        let candy = visualStyle == .candy
        let iconFace: (fill: Color, icon: Color) = {
            switch kind {
            case .tasks:
                let face = tokens.positiveFace
                return (face.fill, face.text)
            case .rewards:
                return (candy ? tokens.candy : tokens.tint, candy ? tokens.ink : tokens.text)
            }
        }()
        return VStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(iconFace.icon)
                .frame(width: 40, height: 40)
                .background(Circle().fill(iconFace.fill))
            Text("\(value)")
                .font(.styleNumber(28))
                .foregroundStyle(tokens.ink)
            Text(label)
                .font(.styleCaption(candy ? 13 : 12.5))
                .foregroundStyle(tokens.inkSoft)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .doodleCardStyle(cornerRadius: tokens.tileRadius)
        .accessibilityElement(children: .combine)
    }
}

/// 空狀態的一句話（B／C 次要字）。
struct SummaryEmptyNote: View {
    let text: String

    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    var body: some View {
        Text(text)
            .font(.styleBody(visualStyle == .candy ? 15 : 14))
            .foregroundStyle(tokens.inkSoft)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 24)
    }
}

/// 導覽列標題（B 18／C 17，§2.5 卡片標題 900，墨色）。
struct SummaryNavTitle: View {
    let text: String

    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    var body: some View {
        Text(text)
            .font(.styleTitle(visualStyle == .candy ? 18 : 17))
            .foregroundStyle(tokens.ink)
    }
}
