import SwiftUI
import SwiftData
import CloudKit

struct ProfilePickerView: View {
    let family: Family
    @Environment(AppState.self) private var appState
    /// Subscribes this view to palette switches so the Color.doodle*
    /// snapshot aliases below re-resolve (see the note in ColorTheme.swift).
    /// The picker is exactly where ThemeManager re-binds to the tapped
    /// child's saved palette, so it must repaint on that switch.
    @Environment(\.doodleTheme) private var theme
    /// 1.17 雙風格（DESIGN_1.17_STYLES.md §3.1「ProfilePickerView」）。選人畫面走
    /// `"default"` 這個 ownerID，角色是 nil，所以 `VisualStyle.clamped(for:)` 會把
    /// 經典簡約夾回手繪塗鴉——`.classic` 分支只是防呆（資料壞掉／預覽），內容和
    /// 手繪塗鴉一樣都是 1.16 原樣。
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens
    /// Set when the parent button is tapped; drives the PIN sheet presentation
    /// and avoids the blank-cover race seen when pairing `Bool` with `if let`
    /// inside the cover closure.
    @State private var pendingParent: ParentHandle?
    /// S2.1.1: after joining a family the device must set its own parent PIN
    /// (snapshots no longer carry one, so the family sits on the well-known
    /// default until this sheet completes).
    @State private var showForcedPINSetup = false
    /// WP2：另一台裝置刪除、等家長在總覽決定的小孩先隱藏（PendingChildDeletions）。
    @AppStorage(PendingChildDeletions.key) private var pendingChildDeletionsRaw = ""

    /// 1.17：依建立時間（同時間再比 id）固定順序。profiles 關聯沒有順序，以前每次啟動卡片位置
    /// 可能不同，孩子要重新找自己的頭像。和其他列出小孩的畫面同一個排序（`sortedInFamilyOrder`）。
    private var children: [UserProfile] {
        (family.profiles ?? []).filter { $0.role == .child }
            .excludingPendingDeletion(pendingChildDeletionsRaw)
            .sortedInFamilyOrder()
    }

    /// 體驗審查 nit：另一台刪除、等家長決定而先隱藏的小孩。小孩找不到自己的頭像時要有一句說明
    /// （決定卡在需要 PIN 的家長總覽）。
    private var hasHiddenChildren: Bool {
        children.count < (family.profiles ?? []).filter { $0.role == .child }.count
    }

    private var parentProfile: UserProfile? {
        (family.profiles ?? []).first { $0.role == .parent }
    }

    /// 小孩卡片區的可用寬度（量到之前是 0，見 ChildCardGridLayout）。
    @State private var cardAreaWidth: CGFloat = 0

    /// 1.17：小孩卡片依可用寬度分排。以前是單一 HStack，3 個以上小孩時每張卡片被擠得比星環
    /// 還窄、內容被截掉又不能左右滑（Austin 2026-09-19 回報）。現在一排放得下幾張就放幾張
    /// （iPhone 2 張、iPad 最多 4 張），其餘換到下一排並置中；1–2 個小孩維持原本並排的樣子。
    private var childCardRows: some View {
        let kids = children
        let layout = ChildCardGridLayout(count: kids.count, availableWidth: cardAreaWidth)
        // 1.17：B／C 不旋轉卡片（§2.3），排間距跟著設計稿的格狀間距（14）縮。
        let styled = !visualStyle.isLegacyLook
        return VStack(spacing: styled ? 14 : 20) {
            ForEach(layout.rows, id: \.self) { row in
                HStack(spacing: ChildCardGridLayout.spacing) {
                    ForEach(row, id: \.self) { index in
                        let child = kids[index]
                        ChildPickerCard(
                            child: child,
                            tilt: styled ? 0 : (index.isMultiple(of: 2) ? -2.5 : 2.5),
                            ringSize: layout.ringSize
                        ) {
                            appState.switchToChild(child)
                        }
                        .frame(width: layout.cardWidth)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { width in
            cardAreaWidth = width
        }
    }

    var body: some View {
        ZStack {
            if visualStyle.isLegacyLook {
                legacyBackdrop
            } else {
                // B＝#EAF6FF＋星點；C＝白底＋暖灰色帶（高 250、下緣圓角 36）＋四個小點
                DoodleBackground(band: .warmGray)
            }

            // Main content
            ScrollViewReader { scrollProxy in
                ScrollView(showsIndicators: false) {
                    if visualStyle.isLegacyLook {
                        legacyContent
                    } else {
                        styledContent
                    }
                }
                #if DEBUG
                // 截圖鉤子（同 DashboardView／SettingsView 那一家）：
                // -screenshotScroll=bottom 捲到「家長管理」按鈕。4 個小孩以內一頁放得下，
                // 5 個小孩時第三排與按鈕在摺線下，simctl 可截圖但不能捲。
                .onAppear {
                    let args = ProcessInfo.processInfo.arguments
                    guard args.contains("-screenshotMode"),
                          args.contains("-screenshotScroll=bottom") else { return }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                        withAnimation(nil) {
                            scrollProxy.scrollTo("pickerBottom", anchor: .bottom)
                        }
                    }
                }
                #endif
            }
        }
        .fullScreenCover(item: $pendingParent) { handle in
            PINEntryView(family: family, parent: handle.profile)
                .environment(appState)
        }
        .sheet(isPresented: $showForcedPINSetup) {
            ChangePINView(family: family, isForcedSetup: true) {
                UserDefaults.standard.removeObject(forKey: "needsPINSetupAfterJoin")
            }
        }
        .onAppear {
            // Post-join forced PIN setup. The flag survives an app kill, so
            // skipping the sheet by force-quitting just re-presents it here.
            if UserDefaults.standard.bool(forKey: "needsPINSetupAfterJoin") {
                if family.isUsingDefaultPIN {
                    showForcedPINSetup = true
                } else {
                    // PIN already changed elsewhere — stale flag, clear it.
                    UserDefaults.standard.removeObject(forKey: "needsPINSetupAfterJoin")
                }
            }
        }
    }

    // MARK: - 1.17 糖果貼紙／清爽繪本（設計稿 B-picker／C-picker）

    private var candy: Bool { visualStyle == .candy }

    private var styledContent: some View {
        VStack(spacing: 18) {
            Spacer(minLength: candy ? 26 : 10)

            // 星寶＋對話框：兩種風格都是橫排置中（1.16 是上下疊）
            HStack(spacing: candy ? 12 : 10) {
                MascotView(mood: .cheer, size: candy ? 84 : 72)
                    .rotationEffect(.degrees(candy ? -6 : 0))
                DoodleSpeechBubble(tailPosition: .leading) {
                    Text("嗨！我是星寶")
                        .font(candy ? .styleTitle(18) : .styleBody(16))
                        .foregroundStyle(tokens.ink)
                }
            }

            // 大標：B 黃貼紙（旋轉 −2°）／C 螢光筆塊
            VStack(spacing: candy ? 10 : 6) {
                styledTitle
                Text("選一個頭像開始玩吧！")
                    .font(.styleBody(15))
                    .foregroundStyle(tokens.inkSoft)
            }

            childCardRows
                .padding(.horizontal, 20)

            if hasHiddenChildren {
                Text("有小孩等家長在「家長管理」確認")
                    .font(.styleCaption(candy ? 14 : 13))
                    .foregroundStyle(tokens.inkSoft)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
            }

            if parentProfile != nil {
                Button {
                    guard let parent = parentProfile else { return }
                    pendingParent = ParentHandle(profile: parent)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(tokens.inkButtonIcon)
                        Text("家長管理")
                            .font(.styleTitle(18))
                        Image(systemName: "arrow.right")
                            .font(.system(size: 15, weight: .black))
                    }
                    .frame(height: candy ? 60 : 58)
                }
                .buttonStyle(.doodle(.darkInk, fullWidth: true))
                .padding(.horizontal, 20)
                .padding(.top, 4)
            }

            Spacer(minLength: 34)
                .id("pickerBottom")
        }
    }

    @ViewBuilder
    private var styledTitle: some View {
        if candy {
            Text("誰在使用？")
                .font(.styleDisplay(30))
                .foregroundStyle(tokens.ink)
                .padding(.horizontal, 26)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(tokens.yellow)
                        .shadow(
                            color: Color(red: 230 / 255, green: 170 / 255, blue: 0).opacity(0.30),
                            radius: 10, x: 0, y: 10
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(Color.white, lineWidth: 4)
                )
                .rotationEffect(.degrees(-2))
        } else {
            Text("誰在使用？")
                .font(.styleDisplay(34))
                .foregroundStyle(tokens.ink)
                .highlighterMark()
        }
    }

    // MARK: - 1.16 手繪 A（經典簡約的防呆路徑，逐像素不動）

    private var legacyBackdrop: some View {
        ZStack {
            // Paper + blobs + ruled lines + scattered stars
            DoodleBackground()
            RuledPaperBackground().ignoresSafeArea()
            ScatteredStars(count: 9).ignoresSafeArea()

            // Corner decorations — sun top-left, cloud below it, rainbow top-right
            VStack(spacing: 0) {
                HStack(alignment: .top) {
                    DoodleSun(size: 72)
                        .rotationEffect(.degrees(-8))
                        .offset(x: 12, y: 6)
                    Spacer()
                    DoodleRainbow(size: 170)
                        .offset(x: 50, y: 4)
                }
                HStack {
                    DoodleCloud(size: 110)
                        .offset(x: -18, y: -10)
                    Spacer()
                }
                Spacer()
            }
            .padding(.top, 10)
            .allowsHitTesting(false)
        }
    }

    private var legacyContent: some View {
        VStack(spacing: 24) {
            Spacer(minLength: 80)

            // Speech bubble + mascot
            VStack(spacing: -4) {
                DoodleSpeechBubble {
                    HStack(spacing: 4) {
                        Text("嗨！我是")
                        Text("星寶").foregroundStyle(Color.doodleInk).bold()
                            .scribbleUnderline()
                        Text("⭐️")
                    }
                    .font(.doodleHandwrite(17))
                    .foregroundStyle(Color.doodleInk)
                }
                MascotView(mood: .cheer, size: 110)
                    .padding(.top, 8)
            }

            // Yellow tilted sticky-note "誰在使用？"
            ZStack {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(Color.starGold)
                    .overlay(
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .stroke(Color.doodleInk, lineWidth: 3)
                    )
                    .background(
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .fill(Color.doodleInk)
                            .offset(x: 4, y: 6)
                    )

                Text("誰在使用？")
                    .font(.doodleDisplay(38))
                    .foregroundStyle(Color.doodleInk)
                    .padding(.horizontal, 36)
                    .padding(.vertical, 14)
            }
            .fixedSize()
            .rotationEffect(.degrees(-2))

            HStack(spacing: 6) {
                Text("👇")
                Text("選一個頭像開始玩吧！")
                    .font(.doodleHandwrite(15))
                    .foregroundStyle(Color.doodleInkSoft)
            }
            .padding(.top, -8)

            // Child cards
            childCardRows
                .padding(.horizontal, 20)

            if hasHiddenChildren {
                Text("有小孩等家長在「家長管理」確認")
                    .font(.doodleHandwrite(15))
                    .foregroundStyle(Color.doodleInkSoft)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
            }

            // Parent gate
            if parentProfile != nil {
                Button {
                    guard let parent = parentProfile else { return }
                    pendingParent = ParentHandle(profile: parent)
                } label: {
                    HStack(spacing: 10) {
                        Text("🔐")
                        Text("家長管理")
                        Text("→").font(.doodleDisplay(22))
                    }
                }
                .buttonStyle(.doodle(.darkInk, fullWidth: true))
                .padding(.horizontal, 20)
                .padding(.top, 4)
            }

            Spacer(minLength: 40)
        }
    }
}

// MARK: - Child card rows

/// 「誰在使用？」小孩卡片的分排計算（純值型別，單元測試見 ChildCardGridLayoutTests）。
struct ChildCardGridLayout: Equatable {
    static let spacing: CGFloat = 16
    /// 卡片最窄寬度：星環縮到最小仍放得下，左右內距與傾斜也有餘裕。
    static let minCardWidth: CGFloat = 150
    static let maxPerRow = 4
    static let fullRingSize: CGFloat = 136
    static let minRingSize: CGFloat = 104

    /// 每排張數。
    let perRow: Int
    /// 每排放 children 的哪幾個（索引範圍，依序）。
    let rows: [Range<Int>]
    /// 每張卡片寬度；nil＝還沒量到寬度，卡片自己撐滿（原本的並排行為）。
    let cardWidth: CGFloat?
    /// 星環直徑（頭像依比例跟著縮）。
    let ringSize: CGFloat

    init(count: Int, availableWidth: CGFloat) {
        guard count > 0 else {
            perRow = 1; rows = []; cardWidth = nil; ringSize = Self.fullRingSize
            return
        }
        let n: Int
        if availableWidth > 0 {
            let fit = Int((availableWidth + Self.spacing) / (Self.minCardWidth + Self.spacing))
            n = max(1, min(count, Self.maxPerRow, fit))
            let width = (availableWidth - Self.spacing * CGFloat(n - 1)) / CGFloat(n)
            cardWidth = width
            // 扣掉卡片左右內距 14×2。現有 iPhone（卡寬 ≥164）都維持原本 136，只有更窄的螢幕才縮。
            ringSize = min(Self.fullRingSize, max(Self.minRingSize, width - 28))
        } else {
            // 第一次排版還沒量到寬度：先照舊最多兩張並排，量到後立刻重排。
            n = min(count, 2)
            cardWidth = nil
            ringSize = Self.fullRingSize
        }
        perRow = n
        rows = stride(from: 0, to: count, by: n).map { $0..<min($0 + n, count) }
    }
}

// MARK: - Child picker card

private struct ChildPickerCard: View {
    let child: UserProfile
    let tilt: Double
    var ringSize: CGFloat = ChildCardGridLayout.fullRingSize
    let onTap: () -> Void

    /// 頭像跟著星環等比例縮放（原設計 136 的星環配 92 的頭像）。
    private var avatarSize: CGFloat { (ringSize * 92 / 136).rounded() }

    @Environment(\.doodleTheme) private var theme
    @Environment(\.visualStyle) private var visualStyle

    /// Per-child palette (same storage key ThemeManager uses after profile
    /// switch). Read so the picker preview already hints the kid's theme.
    /// 1.17：改走 ThemeManager，key 不再在這裡重複定義（§3.1）。
    private var childPalette: DoodlePalette {
        ThemeManager.storedPalette(forOwnerID: child.id.uuidString)
    }

    /// 這張卡用「該小孩自己的主題色」× 選人畫面目前的風格。
    private var childTokens: StyleTokens {
        StyleTokens.resolve(style: visualStyle, palette: childPalette)
    }

    private var bgGradient: LinearGradient {
        // Soft 2-stop pastel gradient — uses the lighter bg tokens so the
        // card stays playful, not oversaturated.
        let t = DoodleTheme.forPalette(childPalette)
        return LinearGradient(
            colors: [t.bgA, t.bgB],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    var body: some View {
        if visualStyle.isLegacyLook {
            legacyBody
        } else {
            styledBody
        }
    }

    // MARK: 1.17 B 糖果貼紙／C 清爽繪本

    /// B：整張卡用該小孩的 `candy` 色＋4pt 白邊＋同色柔影，頭像直接放在卡上；
    /// C：白卡＋1.5pt 邊，頭像放在 108pt 高、該小孩 `tint` 色的圓角框裡。
    /// 兩者都不旋轉、不畫虛線星環（§3.1）。
    private var styledBody: some View {
        let t = childTokens
        let candy = visualStyle == .candy

        return Button(action: onTap) {
            VStack(spacing: candy ? 8 : 10) {
                if candy {
                    // 設計稿（B-picker.dc.html:61）頭像第一層是純白圓，圖示才是
                    // 該小孩的深色（`ringStrong`，對白 3.83–5.22:1）。白底與色
                    // 都要傳進 AvatarView——它內建的漸層圓會蓋掉外面墊的白圓。
                    AvatarView(
                        name: "", iconName: child.avatarName,
                        size: candyAvatarSize, showLabel: false,
                        imageData: child.avatarImageData,
                        tint: t.ringStrong,
                        background: .white
                    )
                    .frame(width: candyAvatarSize, height: candyAvatarSize)
                    .background(Circle().fill(Color.white))
                } else {
                    // C-picker.dc.html:57：`tint` 圓角框裡是白圓＋該小孩的深色，
                    // 圖示用 `text`（對白 5.13–6.35:1）；`vivid` 在白底只有
                    // 2.21–3.53:1，綠色主題會掉到 3.0 以下，所以不用它。
                    AvatarView(
                        name: "", iconName: child.avatarName,
                        size: storybookAvatarSize, showLabel: false,
                        imageData: child.avatarImageData,
                        tint: t.text,
                        background: .white
                    )
                    .frame(maxWidth: .infinity)
                    .frame(height: storybookFrameHeight)
                    .background(
                        RoundedRectangle(cornerRadius: 20, style: .continuous).fill(t.tint)
                    )
                }

                Text(child.name)
                    .font(.styleDisplay(candy ? 22 : 21))
                    .foregroundStyle(t.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)

                HStack(spacing: 6) {
                    Text(ageLabel)
                        .font(.styleCaption(candy ? 14 : 13))
                        .foregroundStyle(candy ? t.ink : t.inkSoft)
                        .padding(.horizontal, 10)
                        .padding(.vertical, candy ? 3 : 4)
                        .background(Capsule().fill(candy ? Color.white : t.warmGray))

                    HStack(spacing: 3) {
                        StyleStar(size: candy ? 15 : 13)
                        Text("\(child.currentStars)")
                            .font(.styleNumber(candy ? 14 : 13))
                            .foregroundStyle(candy ? t.ink : t.starPillText)
                    }
                    .padding(.leading, 7)
                    .padding(.trailing, 10)
                    .padding(.vertical, candy ? 3 : 4)
                    .background(Capsule().fill(candy ? Color.white : Color(hex: "FFF4D6")))
                }
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            }
            .padding(.horizontal, 10)
            .padding(.top, candy ? 16 : 10)
            .padding(.bottom, candy ? 14 : 16)
            .frame(maxWidth: .infinity)
            .doodleCardStyle(
                background: candy ? t.candy : t.surface,
                cornerRadius: candy ? 28 : 26,
                shadowLarge: true
            )
        }
        .buttonStyle(.plain)
        // 名字、年齡與星星數合成一句（設計稿 aria-label「阿倢，8 歲，42 顆星」）。
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("\(child.name)，\(ageLabel)，\(child.currentStars) 顆星"))
        .accessibilityAddTraits(.isButton)
    }

    /// B 的頭像直徑：設計稿 84，窄螢幕時跟著 `ringSize` 縮。
    private var candyAvatarSize: CGFloat { min(84, max(60, ringSize - 20)) }
    /// C 的頭像框高度：設計稿 108，窄螢幕時跟著縮。
    private var storybookFrameHeight: CGFloat { min(108, max(76, ringSize - 16)) }
    /// C 的白圓直徑：設計稿在 108 的 `tint` 框裡放 74pt 白圓
    ///（`C-picker.dc.html:57` 的 `r="37"`），框縮小時等比例跟著縮。
    private var storybookAvatarSize: CGFloat { (storybookFrameHeight * 74 / 108).rounded() }

    // MARK: 1.16 手繪 A（原樣）

    private var legacyBody: some View {
        Button(action: onTap) {
            ZStack {
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .fill(bgGradient)
                    .overlay(
                        RoundedRectangle(cornerRadius: 26, style: .continuous)
                            .stroke(theme.ink, lineWidth: 3)
                    )
                    .background(
                        RoundedRectangle(cornerRadius: 26, style: .continuous)
                            .fill(theme.ink)
                            .offset(x: 4, y: 6)
                    )

                VStack(spacing: 12) {
                    ZStack {
                        DashedStarRing(size: ringSize)
                        // showLabel: false 是必要的——名字由下方的 Text 畫，
                        // AvatarView 內建標籤會在頭像下方多一個空 Text 加 8pt
                        // 間距，讓 ZStack 置中時頭像比星環中心高出約 15pt
                        //（Austin 2026-09-18 實機回報「照片與星環偏掉」）。
                        AvatarView(
                            name: "",
                            iconName: child.avatarName,
                            size: avatarSize,
                            showLabel: false,
                            imageData: child.avatarImageData
                        )
                    }
                    .padding(.top, 10)

                    Text(child.name)
                        .font(.doodleDisplay(26))
                        .foregroundStyle(theme.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)

                    HStack(spacing: 6) {
                        DoodlePill(
                            label: ageLabel,
                            fill: theme.paper
                        )
                        DoodlePill(
                            label: "\(child.currentStars)",
                            icon: "star.fill",
                            fill: theme.paper
                        )
                    }
                    .padding(.bottom, 12)
                }
                .padding(.horizontal, 14)
                .padding(.top, 16)
            }
            .frame(maxWidth: .infinity)
            .rotationEffect(.degrees(tilt))
        }
        .buttonStyle(.plain)
    }

    private var ageLabel: String {
        // Age math lives on UserProfile (1.10 收斂) — the pill shows whole
        // years only, so it reads the shared `age` property.
        if let years = child.age, years > 0 {
            return String(localized: "\(years) 歲")
        }
        return String(localized: "小朋友")
    }
}

/// Identifiable wrapper so `fullScreenCover(item:)` can drive PIN entry
/// without nil-race between `showPINEntry = true` and `pinnedParent` not yet
/// being observed — which showed up as a blank cover in Build 8.
struct ParentHandle: Identifiable {
    let id = UUID()
    let profile: UserProfile
}

private enum OnboardingMode { case create, join }

struct OnboardingView: View {
    /// Subscribes this view to palette switches so the Color.app* snapshot
    /// aliases below re-resolve (see the reactivity note in ColorTheme.swift).
    @Environment(\.doodleTheme) private var theme
    @Environment(\.modelContext) private var modelContext

    /// WP1 item 5：等不到 iCloud 匯入（逾時或鏡射失敗）才進 Onboarding 時的一行說明。
    var importNote: String? = nil
    /// 1.17.4 第 2 項：請 ContentView 直接問 store 有沒有 Family（鏡射到了而 @Query 還是空的時重建畫面）。
    var onCheckArrived: () -> Void = {}

    /// WP1 item 7：「啟用 iCloud 同步」關著時，加入後的家庭快照同步不會跑——加入分頁先說清楚。
    @AppStorage(TravelShareSettings.iCloudSyncKey) private var iCloudSyncEnabled = true
    /// 第四輪審查（資料安全 must）：開關是「離開家庭並清除／只清除這台」為了保護同 Apple ID 的其他
    /// 裝置而關的——家庭快照同步照常（FamilySyncGate），**不能**叫使用者去打開（一打開就把這個 Apple ID
    /// 私有庫裡的舊家庭匯回來）。
    @AppStorage(DeviceLocalWipe.iCloudOffNoticeKey) private var iCloudOffAfterLeaving = false

    // MARK: Mode
    /// 1.17.4 第 2 項：還在等 iCloud 帶家庭過來（重新開啟 App 也一樣）時預設停在「加入」——［不等了］回到加入表單。
    @State private var mode: OnboardingMode = PendingSameAppleIDJoin.load() == nil ? .create : .join

    // MARK: Create-mode state
    @State private var parentName = ""
    @State private var childNames: [String] = ["", ""]
    @FocusState private var focusedField: Int?

    // MARK: Join-mode state
    @State private var joinCode        = ""
    @State private var joinParentName  = ""
    @State private var isSearching     = false
    @State private var foundSnapshot: FamilySnapshotData?
    @State private var joinError: String?
    @State private var isJoining       = false
    /// 1.17.4 第 2 項：查代碼的結果（同一個 Apple ID 的判斷，`SameAppleIDJoinPolicy`）。
    @State private var joinDecision: SameAppleIDJoinDecision = .join
    /// 1.17.4 第 2 項：正在等 iCloud 帶家庭過來（本機狀態 `PendingSameAppleIDJoin`）。非 nil 時整頁換成等待頁。
    @State private var pendingSameAppleID: PendingSameAppleIDJoin? = PendingSameAppleIDJoin.load()
    /// 1.17.4 第 2 項：等待頁按了［不等了，在這台建立一份］——加入表單提醒之後要合併。
    @State private var createsCopyAnyway = false

    // MARK: iCloud status（1.12.1 治本：onboarding 即時偵測與顯示）
    // 加入家庭必須有 iCloud；建立家庭可離線。狀態在回前景與帳號變更
    // 通知時刷新，使用者去「設定」登入後回來，橫幅即自動消失。
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var isICloudSignedIn = CloudKitSyncService.isICloudSignedIn

    // MARK: Helpers (create mode)
    private var validNames: [String] {
        childNames.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
    private var resolvedParentName: String {
        let t = parentName.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? String(localized: "家長") : t
    }

    // MARK: Body

    var body: some View {
        if let pending = pendingSameAppleID {
            // 1.17.4 第 2 項：同一個 Apple ID 建立的家庭，等 iCloud 帶過來（不加入、不建 Family）。
            SameAppleIDJoinWaitingView(familyName: pending.familyName,
                                       notice: SameAppleIDJoin.pendingNotice(),
                                       onKeepWaiting: { onCheckArrived() },
                                       onCreateHere: { createCopyInstead(of: pending) })
        } else {
            onboardingContent
        }
    }

    private var onboardingContent: some View {
        ScrollView {
            VStack(spacing: 28) {
                Spacer(minLength: 20)

                Image(systemName: "star.fill")
                    .font(.system(size: 64))
                    .foregroundStyle(Color.starGold)
                    // iCloud 狀態刷新：回前景（去「設定」登入後返回）與
                    // 帳號變更通知都重讀一次，橫幅/按鈕即時反應。
                    .onChange(of: scenePhase) { _, phase in
                        if phase == .active {
                            isICloudSignedIn = CloudKitSyncService.isICloudSignedIn
                        }
                    }
                    .onReceive(NotificationCenter.default.publisher(
                        for: .NSUbiquityIdentityDidChange)
                        .receive(on: DispatchQueue.main)) { _ in
                        isICloudSignedIn = CloudKitSyncService.isICloudSignedIn
                    }

                Text("點點任務")
                    .font(.largeTitle)
                    .fontWeight(.bold)

                Text("幫助孩子養成好習慣")
                    .font(.title3)
                    .foregroundStyle(.secondary)

                if let importNote {
                    Label {
                        Text(importNote)
                            .font(.footnote)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "icloud.slash")
                            .foregroundStyle(Color.appPrimary)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.appPrimary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                    .padding(.horizontal, 24)
                }

                // Mode picker
                Picker("", selection: $mode) {
                    Text("建立新家庭").tag(OnboardingMode.create)
                    Text("加入現有家庭").tag(OnboardingMode.join)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 40)
                .onChange(of: mode) { _, _ in
                    // reset join state when switching
                    joinCode        = ""
                    joinParentName  = ""
                    foundSnapshot   = nil
                    joinError       = nil
                    joinDecision    = .join
                    createsCopyAnyway = false
                }

                Spacer(minLength: 4)

                if mode == .create {
                    createContent
                } else {
                    joinContent
                }
            }
            .padding()
        }
        .background(Color.appBackground)
    }

    // MARK: - Create content (unchanged)

    private var createContent: some View {
        VStack(spacing: 20) {
            // Parent name
            VStack(alignment: .leading, spacing: 12) {
                Text("家長名稱")
                    .font(.headline)
                HStack(spacing: 12) {
                    Image(systemName: "person.fill")
                        .foregroundStyle(Color.appPrimary)
                    TextField("你的名字（選填）", text: $parentName)
                        .textFieldStyle(.roundedBorder)
                }
            }
            .padding(.horizontal, 40)

            // Child name inputs
            VStack(alignment: .leading, spacing: 12) {
                Text("請輸入小孩的名字")
                    .font(.headline)
                ForEach(childNames.indices, id: \.self) { index in
                    HStack(spacing: 12) {
                        Image(systemName: "face.smiling")
                            .foregroundStyle(Color.appPrimary)
                        TextField("小孩 \(index + 1) 的名字", text: $childNames[index])
                            .textFieldStyle(.roundedBorder)
                            .focused($focusedField, equals: index)
                        if childNames.count > 1 {
                            Button {
                                childNames.remove(at: index)
                            } label: {
                                Image(systemName: "minus.circle.fill")
                                    .foregroundStyle(Color.appDanger)
                            }
                        }
                    }
                }
                if childNames.count < 4 {
                    Button {
                        childNames.append("")
                        focusedField = childNames.count - 1
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "plus.circle.fill")
                            Text("新增小孩")
                        }
                        .font(.subheadline)
                        .foregroundStyle(Color.appPrimary)
                    }
                }
            }
            .padding(.horizontal, 40)

            Button {
                // 1.16 家庭刪除修正（審查 DS-6）：先清掉上一個家庭殘留的代碼——本機家庭
                // 被清空（鏡射、iCloud 帳號切換等）但代碼沒清時會回到這裡；不清的話設定頁
                // 不會產生新代碼，新家庭會同步進舊代碼的雲端記錄，這台還會變成那個家庭的
                // creator。沒做完的「刪除整個家庭」紀錄也屬於舊家庭，一併作廢；旅行引擎
                // 的 state 同理。
                UserDefaults.standard.removeObject(forKey: "familyCode")
                WholeFamilyDeletionJournal.clear()
                FamilyDeletedNotice.clear()
                TravelShareIntro.hasShown = false
                Task { await TravelShareEngine.shared.resetState() }
                DataSeeder.seedInitialData(
                    in: modelContext,
                    childNames: validNames,
                    parentName: resolvedParentName
                )
                // WP1 item 4：家庭代碼在建立家庭時就產生（設定頁不再自動產生——同 Apple ID 的
                // 新裝置經鏡射拿到家庭時會悄悄換代碼、家庭分裂）。建立者的 Apple ID 在第一次
                // 上傳成功時釘住（CloudKitSyncService.performSync）。
                UserDefaults.standard.set(CloudKitSyncService.shared.generateFamilyCode(), forKey: "familyCode")
                // 1.16 家庭刪除修正（R1）：建立新家庭的這台裝置是 creator——只有它有
                // 「刪除整個家庭」。上一個家庭殘留的「加入後待設 PIN」旗標不屬於這個家庭，一併清掉。
                FamilyRoleStore.set(.creator)
                UserDefaults.standard.removeObject(forKey: FamilyRoleStore.needsPINSetupAfterJoinKey)
            } label: {
                Text("開始使用")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .background(
                        RoundedRectangle(cornerRadius: 16)
                            .fill(validNames.isEmpty ? Color.gray : Color.appPrimary)
                    )
            }
            .disabled(validNames.isEmpty)
            .padding(.horizontal, 40)
            .padding(.bottom, 8)

            // 建立家庭不需要 iCloud——未登入時給安心說明而非警示，
            // 呼應 app 的隱私定位（本機可用、登入才同步）。
            if !isICloudSignedIn {
                Label {
                    Text("還沒登入 iCloud 也可以先開始：資料會保存在這台裝置，之後登入 iCloud 即可跨裝置同步。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } icon: {
                    Image(systemName: "icloud.slash")
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 40)
                .padding(.bottom, 20)
            }
        }
    }

    // MARK: - Join content

    /// 加入分頁的 iCloud 警示橫幅：未登入時擋在最前面，附一鍵開設定。
    private var iCloudWarningBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label {
                Text("加入家庭需要 iCloud")
                    .font(.subheadline.bold())
            } icon: {
                Image(systemName: "exclamationmark.icloud.fill")
                    .foregroundStyle(Color.appDanger)
            }
            Text("這台裝置還沒登入 iCloud。請到「設定」最上方登入 Apple 帳號，登入後回到這裡就能繼續。")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    openURL(url)
                }
            } label: {
                Text("打開設定")
                    .font(.caption.bold())
            }
            .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.appDanger.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 40)
    }

    private var joinContent: some View {
        VStack(spacing: 20) {
            if !isICloudSignedIn {
                iCloudWarningBanner
            } else if !iCloudSyncEnabled {
                // WP1 item 7：使用者親手關掉開關時家庭快照同步完全不碰雲端（加入時的查詢是使用者明確要求，
                // 照做）。第四輪審查：開關是清除這台時 App 關的 → 家庭同步照常，只說明、不叫使用者去打開。
                Label {
                    Text(iCloudOffAfterLeaving
                         ? String(localized: "這台在離開家庭時關閉了「啟用 iCloud 同步」。加入後仍會照常和其他家人同步，只是這台的資料不會同步到使用同一個 Apple ID 的其他裝置；不需要為了加入家庭打開它。")
                         : String(localized: "這台裝置的「啟用 iCloud 同步」目前是關閉的。加入後請到「設定」打開，才會和其他家人同步。"))
                        .font(.caption)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "icloud.slash")
                        .foregroundStyle(Color.appPrimary)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.appPrimary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal, 40)
            }
            // Code input row
            VStack(alignment: .leading, spacing: 8) {
                Text("家庭代碼")
                    .font(.headline)
                    .padding(.horizontal, 40)

                HStack(spacing: 10) {
                    // 6–12 chars: new families get 10-char codes (S2.1.2),
                    // pre-1.8 families keep their 6-char ones.
                    TextField("輸入家庭代碼", text: $joinCode)
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.characters)
                        .onChange(of: joinCode) { _, v in
                            joinCode      = String(v.uppercased().prefix(CloudKitSyncService.familyCodeAcceptedLengths.upperBound))
                            foundSnapshot = nil
                            joinError     = nil
                            joinDecision  = .join
                        }

                    Button("查詢") { searchFamily() }
                        .buttonStyle(.borderedProminent)
                        .disabled(joinCode.count < CloudKitSyncService.familyCodeAcceptedLengths.lowerBound
                                  || isSearching || !isICloudSignedIn)
                }
                .padding(.horizontal, 40)
            }

            // Search indicator / error
            if isSearching {
                ProgressView("查詢中…")
                    .padding(.top, 4)
            }
            if let err = joinError {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(Color.appDanger)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 40)
            }

            // Found-family preview + join form
            if let snap = foundSnapshot {
                VStack(alignment: .leading, spacing: 12) {
                    // Preview card
                    VStack(alignment: .leading, spacing: 6) {
                        Label("找到家庭：\(snap.familyName)", systemImage: "house.fill")
                            .font(.headline)
                        // Locale-aware name list (was a hardcoded "、" join)
                        let names = snap.children.map { $0.name }
                            .formatted(.list(type: .and, width: .standard))
                        Text("共 \(snap.children.count) 位小孩：\(names)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 12)
                            .fill(Color.appPrimary.opacity(0.08))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12)
                                    .stroke(Color.appPrimary.opacity(0.25), lineWidth: 1)
                            )
                    )

                    // 1.17.4 第 2 項：同一個 Apple ID 建立的家庭、這台沒有鏡射（照舊加入）／等待頁選了在這台建立一份。
                    if joinDecision == .joinWithWarning || createsCopyAnyway {
                        Label {
                            Text(createsCopyAnyway ? SameAppleIDJoin.createHereConfirmMessage
                                                   : SameAppleIDJoin.joinWithICloudOffWarning)
                                .font(.caption)
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            Image(systemName: "exclamationmark.icloud")
                                .foregroundStyle(Color.appPrimary)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.appPrimary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                    }

                    // Parent name for this device
                    VStack(alignment: .leading, spacing: 8) {
                        Text("你的名字（選填）")
                            .font(.headline)
                        HStack(spacing: 12) {
                            Image(systemName: "person.fill")
                                .foregroundStyle(Color.appPrimary)
                            TextField("家長名稱", text: $joinParentName)
                                .textFieldStyle(.roundedBorder)
                        }
                    }

                    // Join button
                    Button {
                        joinFamily()
                    } label: {
                        HStack(spacing: 8) {
                            if isJoining {
                                ProgressView().tint(.white).controlSize(.small)
                            }
                            Text("加入家庭")
                        }
                        .font(.headline)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(
                            RoundedRectangle(cornerRadius: 16)
                                .fill(isJoining ? Color.gray : Color.appPrimary)
                        )
                    }
                    .disabled(isJoining)
                }
                .padding(.horizontal, 40)
                .padding(.bottom, 20)
            }
        }
    }

    // MARK: - Actions

    private func searchFamily() {
        let code = joinCode.uppercased().trimmingCharacters(in: .whitespaces)
        guard CloudKitSyncService.familyCodeAcceptedLengths.contains(code.count) else { return }
        // 1.12.1：未登入 iCloud 就碰 CloudKit 會在 CKContainer init 直接
        // 閃退（新手機/小孩備用機常見），先擋下並給出可行動的指引。
        guard CloudKitSyncService.isICloudSignedIn else {
            joinError = String(localized: "這台裝置還沒登入 iCloud。請先到「設定」App 登入 iCloud，再回來加入家庭")
            return
        }
        isSearching   = true
        joinError     = nil
        foundSnapshot = nil
        Task {
            do {
                // 1.17.4 第 2 項：同一筆記錄順便判斷 Apple ID 關係。同一個 Apple ID、這台開著 iCloud 同步（鏡射中）→
                // 不加入，等 iCloud 把家庭帶過來；拿不到關係照舊加入（fail-open）。
                let found = try await CloudKitSyncService.shared.lookupFamilyForJoin(code: code)
                isSearching   = false
                let decision = SameAppleIDJoinPolicy.decide(relation: found.relation)
                if decision == .waitForMirror {
                    pendingSameAppleID = SameAppleIDJoin.beginWaiting(code: code, snapshot: found.snapshot)
                    onCheckArrived()
                    return
                }
                joinDecision  = decision
                foundSnapshot = found.snapshot
            } catch {
                // 1.16（R6）：與 SettingsView.performJoin 同一份分類——家庭已被建立者
                // 刪除、真的查不到、連線失敗、需要更新 App 各自說清楚（以前 generic
                // catch 一律顯示「找不到此家庭代碼」）。
                isSearching = false
                joinError   = FamilyJoinFailure(error).message
            }
        }
    }

    private func joinFamily() {
        guard let snapshot = foundSnapshot else { return }
        isJoining = true
        // trim 與 searchFamily 一致：帶空白的代碼（訊息複製貼上常見）若原樣
        // 入庫，之後每次 sync 會組出不同的 recordID，家庭資料就此分裂。
        let code  = joinCode.uppercased().trimmingCharacters(in: .whitespaces)
        let name  = joinParentName.trimmingCharacters(in: .whitespaces)

        // 1.17.4 第 2 項：動手前再數一次 store 裡的 Family——查詢之後、按加入之前鏡射先到了（Onboarding 只在沒有
        // Family 時出現，但畫面要等 @Query 刷新才換掉）。有就不建，改走同一個接上（`SameAppleIDJoin`）。
        if let outcome = SameAppleIDJoin.relinkIfStoreHasFamily(code: code, snapshot: snapshot, context: modelContext) {
            isJoining = false
            switch outcome {
            case .waiting:
                pendingSameAppleID = PendingSameAppleIDJoin.load()
            case .notRelated:
                // 1.17.4 審查 P3-10：@Query 一刷新這頁就換掉、這行字幾乎看不到；原因同時記在等待狀態上
                // （`SameAppleIDJoin.pendingNotice`），換頁之後由等待頁（或設定頁「家庭代碼遺失」卡）講。
                joinError = SameAppleIDJoin.unrelatedFamilyInStoreMessage
            case .attached, .alreadyLinked, .noPending:
                break
            }
            onCheckArrived()
            return
        }

        // 1. Create a bare Family. PRIVACY (S2.1.1): snapshots no longer
        //    carry the parent PIN, so nothing is inherited here. The family
        //    starts on the well-known default "0000" — and the flag below
        //    forces this device straight into a "set your own parent PIN"
        //    sheet, so the default never survives a join.
        let family = Family(name: snapshot.familyName, parentPIN: "0000")
        modelContext.insert(family)

        // 2. Create the joining parent (they can change the PIN in Settings)
        let parent = UserProfile(
            family: family,
            name: name.isEmpty ? String(localized: "家長") : name,
            role: .parent,
            avatarName: "person.fill"
        )
        modelContext.insert(parent)

        // 3. Populate with snapshot data via the merge engine (v4). The
        //    freshly-created family is empty, so this amounts to a straight
        //    import — but going through merge keeps a single code path and
        //    inherits its tombstone semantics.
        do {
            try SnapshotMergeService.mergeRemote(snapshot, into: family, context: modelContext)
        } catch {
            isJoining = false
            joinError = String(localized: "套用家庭資料時發生錯誤，請重試")
            // rollback 而非 delete(family)：merge 失敗時 apply 可能已經
            // rollback 過，family/parent 這兩筆未落盤的 insert 已被銷毀，
            // 再對失效的 model 呼叫 delete 會直接 fatal。rollback 冪等，
            // 兩種情況（apply 已回滾／merge 前段就 throw）都安全清乾淨，
            // 也一併撤銷孤兒 parent。
            modelContext.rollback()
            return
        }

        // 4. Persist family code so future syncs use the same shared record
        UserDefaults.standard.set(code, forKey: "familyCode")
        // 1.16 家庭刪除修正（R1）：用代碼加入的裝置是 member——只能離開家庭並清除
        // 這台裝置，沒有刪除整個家庭的入口。舊家庭沒做完的刪除紀錄一併作廢。
        FamilyRoleStore.set(.member)
        WholeFamilyDeletionJournal.clear()
        FamilyDeletedNotice.clear()
        // 1.16 旅行共享：換了家庭 → 引擎 state 作廢（冪等）、說明卡下次進旅行頁再看一次。
        // WP3：待清單裡同代碼的舊項目作廢（重新加入後不能被回前景的重試刪掉共享區域）。
        TravelShareSettings.removePendingZoneWipe(familyCode: code)
        TravelShareIntro.hasShown = false
        Task { await TravelShareEngine.shared.resetState() }

        // 5. Force a parent-PIN setup on first arrival at the profile picker
        //    (S2.1.1) — cleared once a non-default PIN has been set.
        UserDefaults.standard.set(true, forKey: "needsPINSetupAfterJoin")

        // Deliberately NO upload here: the snapshot we just applied came from
        // the cloud, so an immediate push carries no new information. The
        // next sync() (cold start / scene-active / first mutation) runs the
        // full read-merge-write pass, and because uploads are built from the
        // merged store the 1.7 "empty-children snapshot wipes the family"
        // bug class is gone.

        isJoining = false
        // ContentView will automatically navigate to ProfilePickerView
        // because the @Query families array is now non-empty.
    }

    /// 1.17.4 第 2 項：等待頁的［不等了，在這台建立一份］（確認之後）。等待清掉、回到加入表單（代碼帶好、重新查一次），
    /// 照舊由家長按［加入家庭］——之後 iCloud 帶來原本的資料時會出現兩份，表單上提醒要到設定合併。
    private func createCopyInstead(of pending: PendingSameAppleIDJoin) {
        PendingSameAppleIDJoin.clear()
        pendingSameAppleID = nil
        mode = .join
        joinCode = pending.code
        createsCopyAnyway = true
        guard CloudKitSyncService.isICloudSignedIn else {
            joinError = String(localized: "這台裝置還沒登入 iCloud。請先到「設定」App 登入 iCloud，再回來加入家庭")
            return
        }
        isSearching = true
        joinError = nil
        Task {
            do {
                let snap = try await CloudKitSyncService.shared.fetchSnapshot(code: pending.code)
                isSearching = false
                joinDecision = .join
                foundSnapshot = snap
            } catch {
                isSearching = false
                joinError = FamilyJoinFailure(error).message
            }
        }
    }
}
