import SwiftUI
import SwiftData
import PhotosUI

struct MyProfileView: View {
    @Environment(AppState.self) private var appState
    /// Subscribes this view to palette switches so the Color.app* snapshot
    /// aliases below re-resolve (see the reactivity note in ColorTheme.swift).
    @Environment(\.doodleTheme) private var theme
    /// 1.17 雙風格（DESIGN_1.17_STYLES.md §3.1「MyProfileView」）：整頁從系統白卡
    /// 改成 B-me／C-me 的結構。小孩端只會是 candy／storybook
    /// （`VisualStyle.clamped(for:)` 把 classic 夾回 candy），所以不保留 1.16 分支。
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens
    @Environment(\.modelContext) private var modelContext
    @Query private var allProfiles: [UserProfile]
    @State private var showAvatarPicker = false
    @State private var showBirthDateEditor = false
    /// S2.1.4: editing the birth date from the child side goes through a
    /// parent-PIN gate first.
    @State private var showBirthDateGate = false
    @State private var saveError: String?

    private var child: UserProfile? {
        guard let id = appState.currentProfile?.id else { return nil }
        return allProfiles.first { $0.id == id }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                DoodleAtmosphere()
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 14) {
                            // 頂列：大標＋星星數膠囊
                            pageHeader

                            // 個人卡（頭像、名字、年齡與累積星星）
                            profileHeader

                            // 畫面風格（小孩兩張卡：糖果貼紙／清爽繪本）
                            VisualStyleSwitcher()

                            // 主題顏色（四個圓點）
                            DoodlePaletteSwitcher()

                            // 換頭像（相簿照片要家長 PIN）
                            avatarRow

                            // Weekly summary link
                            if let child {
                                NavigationLink {
                                    WeeklySummaryView(childFilter: child)
                                } label: {
                                    weeklySummaryCard
                                }
                                .buttonStyle(.plain)
                                #if DEBUG
                                // 1.17 截圖鉤子的中段錨點：-screenshotScroll=middle
                                // 從這裡往下帶到「等級」區（simctl 不能捲）。
                                .id(Self.middleSectionAnchor)
                                #endif
                            }

                            // Level progress
                            levelSection

                            // Stats
                            statsSection

                            // Agreements (1.9 約定機制)
                            agreementSection
                                .id(Self.agreementSectionAnchor)

                            // Badges
                            badgesSection
                        }
                        .padding()
                    }
                    // 今天頁的今日約定卡點擊 → 切到本 tab 並捲至約定記錄區。
                    // token 在切 tab 前就設好：本頁已載入時走 onChange，
                    // 首次載入／重新出現時走 onAppear，兩邊都消費同一 token。
                    .onChange(of: appState.scrollToAgreementsToken) { _, token in
                        if token != nil { scrollToAgreements(proxy) }
                    }
                    .onAppear {
                        if appState.scrollToAgreementsToken != nil {
                            scrollToAgreements(proxy)
                        }
                        #if DEBUG
                        // 截圖鉤子（同 DashboardView／SettingsView 家族）：
                        // -screenshotScroll=bottom 捲到「約定記錄」區，讓本週總覽、
                        // 等級、統計、約定、徽章這五個區塊入鏡（simctl 不能捲）。
                        let args = ProcessInfo.processInfo.arguments
                        if args.contains("-screenshotMode"),
                           args.contains("-screenshotScroll=bottom") {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                                proxy.scrollTo(Self.agreementSectionAnchor, anchor: .center)
                            }
                        }
                        // -screenshotScroll=middle 捲到「本週總覽」卡頂，
                        // 讓本週總覽與等級兩區同時入鏡（bottom 那張拍不到）。
                        if args.contains("-screenshotMode"),
                           args.contains("-screenshotScroll=middle") {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                                proxy.scrollTo(Self.middleSectionAnchor, anchor: .top)
                            }
                        }
                        #endif
                    }
                }
            }
            // 1.17：大標改由內容的 pageHeader 承擔（設計稿頂列＝「我的」＋星星膠囊）。
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        appState.logout()
                    } label: {
                        Image(systemName: "house.fill")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .sheet(isPresented: $showAvatarPicker) {
                if let child {
                    ChildAvatarPickerSheet(child: child)
                }
            }
            .sheet(isPresented: $showBirthDateGate) {
                if let family = child?.family {
                    ParentPINGateSheet(
                        family: family,
                        subtitle: String(localized: "修改生日需要家長同意，請輸入家長 PIN。")
                    ) {
                        // Defer past the gate's dismissal animation so
                        // SwiftUI doesn't swallow the follow-up sheet.
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                            showBirthDateEditor = true
                        }
                    }
                }
            }
            .sheet(isPresented: $showBirthDateEditor) {
                if let child {
                    ChildBirthDateSheet(child: child)
                }
            }
            .alert("儲存失敗", isPresented: Binding(
                get: { saveError != nil },
                set: { if !$0 { saveError = nil } }
            )) {
                Button("確定", role: .cancel) { saveError = nil }
            } message: {
                Text("儲存資料時發生錯誤，請重試。")
            }
        }
    }

    private var candy: Bool { visualStyle == .candy }

    /// 頂列：大標「我的」（B 黃塗痕／C 螢光筆感的波浪）＋右側星星數膠囊。
    private var pageHeader: some View {
        HStack(alignment: .center) {
            Text("我的")
                .font(.styleDisplay(26))
                .foregroundStyle(tokens.ink)
                .highlighterMark()
            Spacer(minLength: 8)
            StarBadge(count: child?.currentStars ?? 0)
        }
        .padding(.bottom, 2)
    }

    /// 個人卡（B-me／C-me）：B＝主題糖果色卡＋84pt 頭像＋白色小膠囊；
    /// C＝白卡＋88pt 主題淡色頭像框＋暖灰／淡黃膠囊。
    private var profileHeader: some View {
        HStack(spacing: candy ? 14 : 16) {
            avatarThumb

            VStack(alignment: .leading, spacing: 8) {
                Text(child?.name ?? "")
                    .font(.styleDisplay(candy ? 26 : 24))
                    .foregroundStyle(tokens.ink)

                HStack(spacing: 6) {
                    agePill
                    totalStarsPill
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, candy ? 10 : 12)
        .padding(.trailing, 16)
        .padding(.vertical, candy ? 8 : 12)
        .frame(maxWidth: .infinity, minHeight: candy ? 112 : 0, alignment: .leading)
        .doodleCardStyle(
            background: candy ? tokens.candy : tokens.surface,
            cornerRadius: candy ? 28 : 24,
            shadowLarge: true
        )
    }

    @ViewBuilder
    private var avatarThumb: some View {
        if candy {
            // 糖果色卡上頭像本身就是白圓（`B-me.dc.html:45`，84 的 svg 裡 r=46）。
            // 白底要傳進 AvatarView——它內建的淡色漸層會蓋掉外面墊的白圓。
            AvatarView(
                name: child?.name ?? "",
                iconName: child?.avatarName ?? "person.circle",
                size: 76,
                showLabel: false,
                imageData: child?.avatarImageData,
                tint: tokens.ringStrong,
                background: tokens.surface
            )
            .frame(width: 84, height: 84)
            .background(Circle().fill(tokens.surface))
        } else {
            // `C-me.dc.html:37-40`：88pt 的 `tint` 圓角框裡放約 62pt 白圓
            //（80 的 svg 裡 r=37）。白圓放到 76 會把 tint 框壓成一圈細邊。
            AvatarView(
                name: child?.name ?? "",
                iconName: child?.avatarName ?? "person.circle",
                size: 62,
                showLabel: false,
                imageData: child?.avatarImageData,
                tint: tokens.text,
                background: tokens.surface
            )
            .frame(width: 88, height: 88)
            .background(
                RoundedRectangle(cornerRadius: 22, style: .continuous).fill(tokens.tint)
            )
        }
    }

    /// 年齡膠囊仍是生日編輯入口（S2.1.4 家長 PIN 閘門）。
    /// 1.17（§5.2「所有可點元件 ≥ 44×44」）：膠囊本身維持設計稿尺寸，
    /// 外面再包一層 44pt 的可點區（`contentShape` 讓整塊都吃得到點擊）。
    private var agePill: some View {
        Button {
            if child?.family != nil {
                showBirthDateGate = true
            } else {
                showBirthDateEditor = true
            }
        } label: {
            HStack(spacing: 4) {
                if let ageString = child?.ageYearsMonthsString {
                    Text(ageString)
                } else {
                    Text("設定生日")
                }
                Image(systemName: "pencil")
                    .font(.system(size: 10, weight: .bold))
            }
            .font(.styleBody(candy ? 14 : 13))
            .foregroundStyle(candy ? tokens.ink : tokens.inkSoft)
            .padding(.horizontal, 10)
            .padding(.vertical, candy ? 3 : 4)
            .background(Capsule().fill(candy ? tokens.surface : tokens.warmGray))
            // 命中區撐到 44pt：膠囊本體約 23pt，上下各加 11pt ＝ 45pt（§5.2 要求 ≥44）。
            // 負 padding 把版面盒縮回原尺寸，否則 profileHeader 的 VStack 會把名字
            // 往上推約 10pt（第 3 批複查 S4）。
            .padding(11)
            .contentShape(Rectangle())
            .padding(-11)
        }
        .buttonStyle(.plain)
        .accessibilityHint("修改生日")
    }

    private var totalStarsPill: some View {
        HStack(spacing: 3) {
            StyleStar(size: candy ? 15 : 14)
            Text("累積 \(child?.totalStarsEarned ?? 0) 顆")
                .font(.styleBody(candy ? 14 : 13))
                .foregroundStyle(candy ? tokens.ink : tokens.starPillText)
        }
        .padding(.leading, 7)
        .padding(.trailing, 10)
        .padding(.vertical, candy ? 3 : 4)
        .background(Capsule().fill(candy ? tokens.surface : Color(hex: "FFF4D6")))
        .accessibilityElement(children: .combine)
    }

    /// 換頭像列（設計稿 B-me／C-me 底部）：相簿照片在 Sheet 內還會再過一次
    /// 家長 PIN（S2.1.4），所以副標直接講清楚。
    private var avatarRow: some View {
        Button {
            showAvatarPicker = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "person.crop.circle")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(candy ? tokens.ink : tokens.button)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(candy ? tokens.ringTrack : tokens.tint))

                VStack(alignment: .leading, spacing: 1) {
                    Text("換頭像")
                        .font(.styleTitle(candy ? 18 : 17))
                        .foregroundStyle(tokens.ink)
                    Text("選照片要請爸媽輸入密碼")
                        .font(.styleCaption(candy ? 13 : 12.5))
                        .foregroundStyle(tokens.inkSoft)
                }
                Spacer(minLength: 4)

                Image(systemName: "lock.fill")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(candy ? tokens.inkButtonIcon : tokens.inkSoft)
                    .frame(width: candy ? 40 : 38, height: candy ? 40 : 38)
                    .background(Circle().fill(candy ? tokens.inkButtonFill : tokens.warmGray))
            }
            .padding(.leading, candy ? 8 : 10)
            .padding(.trailing, candy ? 10 : 12)
            .frame(height: 64)
            .frame(maxWidth: .infinity)
            .doodleCardStyle(cornerRadius: candy ? 22 : 20)
        }
        .buttonStyle(.plain)
    }

    private var weeklySummaryCard: some View {
        HStack(spacing: 12) {
            Image(systemName: "calendar")
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(candy ? tokens.ink : tokens.button)
                .frame(width: 44, height: 44)
                .background(Circle().fill(candy ? tokens.ringTrack : tokens.tint))
            VStack(alignment: .leading, spacing: 1) {
                Text("本週總覽")
                    .font(.styleTitle(candy ? 18 : 17))
                    .foregroundStyle(tokens.ink)
                Text("看看本週的任務和獎勵")
                    .font(.styleCaption(candy ? 13 : 12.5))
                    .foregroundStyle(tokens.inkSoft)
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(tokens.inkSoft)
        }
        .padding(.leading, candy ? 8 : 10)
        .padding(.trailing, 14)
        .frame(height: 64)
        .frame(maxWidth: .infinity)
        .doodleCardStyle(cornerRadius: candy ? 22 : 20)
    }

    private var levelSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(storedSymbol: child?.levelIcon ?? "leaf")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(candy ? tokens.ink : tokens.text)
                Text(child?.levelName ?? "")
                    .font(.styleTitle(16))
                    .foregroundStyle(tokens.ink)
                Spacer()
                Text("累計 \(child?.totalStarsEarned ?? 0) 星")
                    .font(.styleCaption(12.5))
                    .foregroundStyle(tokens.inkSoft)
            }

            // Progress bar — B 用 ringTrack/ringStrong，C 用 track/vivid
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(candy ? tokens.ringTrack : tokens.track)
                        .frame(height: 12)

                    Capsule()
                        .fill(candy ? tokens.ringStrong : tokens.vivid)
                        .frame(width: geo.size.width * (child?.levelProgress ?? 0), height: 12)
                        .animation(.easeInOut, value: child?.levelProgress)
                }
            }
            .frame(height: 12)

            // Next level info
            if let child, let next = child.nextLevelTier {
                let remaining = max(0, next.required - child.totalStarsEarned)
                Text("還差 \(remaining) 星升級為「\(next.name)」")
                    .font(.styleCaption(12.5))
                    .foregroundStyle(tokens.inkSoft)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle(cornerRadius: 24)
    }

    private var statsSection: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                StatCard(
                    title: String(localized: "目前星星"),
                    value: "\(child?.currentStars ?? 0)",
                    icon: "star.fill",
                    color: tokens.starFill
                )
                StatCard(
                    title: String(localized: "累積已獲得"),
                    value: "\(child?.totalStarsEarned ?? 0)",
                    icon: "star.circle.fill",
                    color: tokens.starFill
                )
                StatCard(
                    title: String(localized: "累積已兌換"),
                    value: "\(totalStarsSpent)",
                    icon: "gift.fill",
                    color: candy ? tokens.ink : tokens.text
                )
            }
            HStack(spacing: 12) {
                StatCard(
                    title: String(localized: "連續天數"),
                    value: "\(child?.streakRecord?.effectiveStreak ?? 0)",
                    icon: "flame.fill",
                    color: Color(hex: "FF7A3D")
                )
                StatCard(
                    title: String(localized: "最長紀錄"),
                    value: "\(child?.streakRecord?.longestStreak ?? 0)",
                    icon: "trophy.fill",
                    color: candy ? tokens.ink : tokens.text
                )
            }
        }
    }

    /// Total stars a child has actually spent on approved redemptions.
    /// Requested-but-denied redemptions return stars and shouldn't count.
    private var totalStarsSpent: Int {
        guard let child else { return 0 }
        return (child.redemptions ?? [])
            .filter { $0.status == .approved }
            .reduce(0) { $0 + $1.pointsSpent }
    }

    // MARK: - 和爸媽的約定 (1.9)

    /// ScrollViewReader 錨點：今天頁的今日約定卡跳轉目的地。
    private static let agreementSectionAnchor = "agreementSection"

    #if DEBUG
    /// 1.17 截圖鉤子的中段錨點（-screenshotScroll=middle）。只在 DEBUG 編進去。
    private static let middleSectionAnchor = "profileMiddleSection"
    #endif

    /// 消費 scrollToAgreementsToken：等 tab 切換動畫落定再捲到約定記錄區。
    private func scrollToAgreements(_ proxy: ScrollViewProxy) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            withAnimation(.easeInOut(duration: 0.5)) {
                proxy.scrollTo(Self.agreementSectionAnchor, anchor: .top)
            }
            appState.scrollToAgreementsToken = nil
        }
    }

    /// Records shown to the child: everything the parent recorded, newest
    /// first (capped so an old pile of redeemed cards doesn't bury the page).
    private var agreementRecords: [PenaltyRecord] {
        (child?.penaltyRecords ?? [])
            .sorted { $0.createdAt > $1.createdAt }
            .prefix(10)
            .map { $0 }
    }

    private var agreementSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("和爸媽的約定")
                    .font(.styleHeadline(candy ? 19 : 18))
                    .foregroundStyle(tokens.ink)
                    .scribbleUnderline()
                Text("🤝")
                    .font(.system(size: 18))
            }
            Text("說好的事，做到就把星星賺回來！")
                .font(.styleCaption(13))
                .foregroundStyle(tokens.inkSoft)

            if agreementRecords.isEmpty {
                VStack(spacing: 6) {
                    MascotView(mood: .happy, size: 56)
                    Text("沒有新的約定，你好棒！")
                        .font(.styleBody(15))
                        .foregroundStyle(tokens.inkSoft)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
            } else {
                VStack(spacing: 12) {
                    ForEach(agreementRecords, id: \.id) { record in
                        AgreementRecordCard(record: record, style: .child)
                    }
                }
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle(cornerRadius: 24)
    }

    private var badgesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("成就徽章")
                .font(.styleTitle(16))
                .foregroundStyle(tokens.ink)

            let earnedIds = Set((child?.achievements ?? []).map { $0.badgeId })

            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 16) {
                ForEach(BadgeDefinition.all, id: \.id) { badge in
                    let earned = earnedIds.contains(badge.id)
                    VStack(spacing: 4) {
                        Image(systemName: badge.iconName)
                            .font(.system(size: 22, weight: .bold))
                            // 1.17：未獲得改用 inkSoft 40%（不再是 .gray 0.3）
                            .foregroundStyle(earned
                                             ? (candy ? tokens.ink : tokens.text)
                                             : tokens.inkSoft.opacity(0.4))
                        Text(badge.name)
                            .font(.styleCaption(11.5))
                            .foregroundStyle(earned ? tokens.ink : tokens.inkSoft.opacity(0.6))
                            .multilineTextAlignment(.center)
                    }
                }
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle(cornerRadius: 24)
    }
}

// MARK: - Avatar picker sheet (child-side)

struct ChildAvatarPickerSheet: View {
    let child: UserProfile
    /// Subscribes this view to palette switches so the Color.app* snapshot
    /// aliases below re-resolve (see the reactivity note in ColorTheme.swift).
    @Environment(\.doodleTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @State private var selection: String = ""
    @State private var photoItem: PhotosPickerItem?
    @State private var pickedImageData: Data?
    @State private var saveError: String?
    @State private var loadingPhoto = false
    /// When non-nil, presents the crop sheet on top of this picker.
    @State private var cropSourceImage: UIImage?
    /// S2.1.4: choosing a REAL photo needs a parent's PIN once per visit to
    /// this sheet; the built-in doodle icons below stay freely switchable.
    @State private var showPhotoGate = false
    @State private var photoPickerPresented = false
    @State private var pinVerifiedThisSession = false

    var body: some View {
        NavigationStack {
            Form {
                Section("目前頭像") {
                    HStack {
                        Spacer()
                        avatarPreview
                        Spacer()
                    }
                    .listRowBackground(Color.clear)
                }

                Section("從相簿選擇") {
                    Button {
                        requestPhotoPicker()
                    } label: {
                        Label(pickedImageData != nil
                              ? String(localized: "更換照片")
                              : String(localized: "選擇照片"),
                              systemImage: "photo.on.rectangle.angled")
                    }
                    if pickedImageData != nil {
                        Button(role: .destructive) {
                            pickedImageData = nil
                            photoItem = nil
                        } label: {
                            Label("移除照片", systemImage: "xmark.circle")
                        }
                    }
                    if loadingPhoto {
                        HStack {
                            ProgressView().controlSize(.small)
                            Text("載入中…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section("或選擇圖示") {
                    AvatarPickerGrid(
                        options: ChildAvatarCatalog.options,
                        selection: $selection
                    )
                }
            }
            .navigationTitle("頭像")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("儲存") { save() }
                }
            }
            .alert("儲存失敗", isPresented: Binding(
                get: { saveError != nil },
                set: { if !$0 { saveError = nil } }
            )) {
                Button("確定", role: .cancel) { saveError = nil }
            } message: {
                Text("儲存資料時發生錯誤，請重試。")
            }
            .onAppear {
                selection = child.avatarName
                pickedImageData = child.avatarImageData
            }
            .photosPicker(
                isPresented: $photoPickerPresented,
                selection: $photoItem,
                matching: .images,
                photoLibrary: .shared()
            )
            .sheet(isPresented: $showPhotoGate) {
                if let family = child.family {
                    ParentPINGateSheet(
                        family: family,
                        subtitle: String(localized: "用相簿照片當頭像需要家長同意，請輸入家長 PIN。")
                    ) {
                        pinVerifiedThisSession = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                            photoPickerPresented = true
                        }
                    }
                }
            }
            .onChange(of: photoItem) { _, newValue in
                loadPhoto(newValue)
            }
            .fullScreenCover(item: Binding<CropImageHandle?>(
                get: { cropSourceImage.map { CropImageHandle(image: $0) } },
                set: { cropSourceImage = $0?.image }
            )) { handle in
                PhotoCropSheet(
                    sourceImage: handle.image,
                    onConfirm: { data in
                        pickedImageData = data
                        cropSourceImage = nil
                    },
                    onCancel: {
                        cropSourceImage = nil
                    }
                )
            }
        }
    }

    /// S2.1.4 gate: the system photo picker opens only after a parent PIN
    /// (verified once per presentation of this sheet). Falls through when
    /// the family link is missing — never lock a child out on broken data.
    private func requestPhotoPicker() {
        if pinVerifiedThisSession || child.family == nil {
            photoPickerPresented = true
        } else {
            showPhotoGate = true
        }
    }

    @ViewBuilder
    private var avatarPreview: some View {
        if let data = pickedImageData, let uiImage = UIImage(data: data) {
            Image(uiImage: uiImage)
                .resizable()
                .scaledToFill()
                .frame(width: 100, height: 100)
                .clipShape(Circle())
                .overlay(Circle().stroke(Color.appPrimary.opacity(0.3), lineWidth: 2))
        } else {
            AvatarView(
                name: child.name,
                iconName: selection.isEmpty ? child.avatarName : selection,
                size: 100,
                showLabel: false
            )
        }
    }

    private func loadPhoto(_ item: PhotosPickerItem?) {
        guard let item else { return }
        loadingPhoto = true
        Task {
            let data = try? await item.loadTransferable(type: Data.self)
            await MainActor.run {
                loadingPhoto = false
                // Reset the picker selection so the same photo can be picked
                // again later if the user cancels the crop.
                photoItem = nil
                if let data, let image = UIImage(data: data) {
                    cropSourceImage = image
                }
            }
        }
    }

    private func save() {
        child.avatarImageData = pickedImageData
        // Keep avatarName in sync so rows without image support still render.
        if pickedImageData == nil {
            child.avatarName = selection
        }
        child.updatedAt = Date()
        do {
            try modelContext.save()
            dismiss()
        } catch {
            saveError = error.localizedDescription
        }
    }
}

// MARK: - Birthdate picker sheet (child-side)

struct ChildBirthDateSheet: View {
    let child: UserProfile
    /// Subscribes this view to palette switches so the Color.app* snapshot
    /// aliases below re-resolve (see the reactivity note in ColorTheme.swift).
    @Environment(\.doodleTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @State private var hasBirthDate: Bool = false
    @State private var birthDate: Date = Date()
    @State private var saveError: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("出生年月日") {
                    Toggle("設定生日", isOn: $hasBirthDate)
                    if hasBirthDate {
                        DatePicker(
                            "出生日期",
                            selection: $birthDate,
                            in: ...Date(),
                            displayedComponents: .date
                        )
                        .datePickerStyle(.wheel)
                    }
                }
                if hasBirthDate {
                    Section {
                        HStack {
                            Text("現在")
                            Spacer()
                            // Single source of truth for the age label (1.10)
                            Text(UserProfile.ageYearsMonthsString(from: birthDate))
                                .foregroundStyle(Color.appPrimary)
                                .fontWeight(.medium)
                        }
                    }
                }
            }
            .navigationTitle("生日")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("儲存") {
                        child.birthDate = hasBirthDate ? birthDate : nil
                        child.updatedAt = Date()
                        do {
                            try modelContext.save()
                            dismiss()
                        } catch {
                            saveError = error.localizedDescription
                        }
                    }
                }
            }
            .alert("儲存失敗", isPresented: Binding(
                get: { saveError != nil },
                set: { if !$0 { saveError = nil } }
            )) {
                Button("確定", role: .cancel) { saveError = nil }
            } message: {
                Text("儲存資料時發生錯誤，請重試。")
            }
            .onAppear {
                hasBirthDate = child.birthDate != nil
                birthDate = child.birthDate ?? (Calendar.current.date(byAdding: .year, value: -5, to: Date()) ?? Date())
            }
        }
    }
}

struct StatCard: View {
    let title: String
    let value: String
    let icon: String
    let color: Color

    @Environment(\.styleTokens) private var tokens

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(color)
            Text(value)
                .font(.styleNumber(22))
                .foregroundStyle(tokens.ink)
            Text(title)
                .font(.styleCaption(12))
                .foregroundStyle(tokens.inkSoft)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .doodleCardStyle(cornerRadius: tokens.tileRadius)
    }
}
