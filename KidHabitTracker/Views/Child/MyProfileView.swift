import SwiftUI
import SwiftData
import PhotosUI

struct MyProfileView: View {
    @Environment(AppState.self) private var appState
    /// Subscribes this view to palette switches so the Color.app* snapshot
    /// aliases below re-resolve (see the reactivity note in ColorTheme.swift).
    @Environment(\.doodleTheme) private var theme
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
                        VStack(spacing: 24) {
                            // Avatar and level
                            profileHeader

                            // Weekly summary link
                            if let child {
                                NavigationLink {
                                    WeeklySummaryView(childFilter: child)
                                } label: {
                                    weeklySummaryCard
                                }
                                .buttonStyle(.plain)
                            }

                            // Level progress
                            levelSection

                            // Stats
                            statsSection

                            // Agreements (1.9 約定機制)
                            agreementSection
                                .id(Self.agreementSectionAnchor)

                            // Theme picker (doodle palette)
                            DoodlePaletteSwitcher()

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
                    }
                }
            }
            .navigationTitle("我的")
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

    private var profileHeader: some View {
        VStack(spacing: 12) {
            Button {
                showAvatarPicker = true
            } label: {
                ZStack(alignment: .bottomTrailing) {
                    AvatarView(
                        name: child?.name ?? "",
                        iconName: child?.avatarName ?? "person.circle",
                        size: 80,
                        showLabel: false,
                        imageData: child?.avatarImageData
                    )
                    Image(systemName: "pencil.circle.fill")
                        .font(.title2)
                        .foregroundStyle(Color.appPrimary, Color.white)
                        .offset(x: 4, y: 4)
                }
            }
            .buttonStyle(.plain)

            Text(child?.name ?? "")
                .font(.title3)
                .fontWeight(.semibold)

            Text(child?.levelName ?? "")
                .font(.headline)
                .foregroundStyle(Color.appPrimary)

            // Birthdate / age row — parent-PIN gated on the child side
            // (S2.1.4); falls through directly only if the family link is
            // somehow broken (never expected in practice).
            Button {
                if child?.family != nil {
                    showBirthDateGate = true
                } else {
                    showBirthDateEditor = true
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "gift.circle.fill")
                        .foregroundStyle(Color.appSecondary)
                    if let ageString = child?.ageYearsMonthsString {
                        Text(ageString)
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                    } else {
                        Text("設定生日")
                            .font(.subheadline)
                            .foregroundStyle(Color.appPrimary)
                    }
                    Image(systemName: "pencil")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    Capsule().fill(Color(.systemBackground))
                )
                .overlay(
                    Capsule().stroke(Color.gray.opacity(0.2), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
        }
    }

    private var weeklySummaryCard: some View {
        HStack(spacing: 12) {
            Image(systemName: "calendar")
                .font(.title3)
                .foregroundStyle(Color.appPrimary)
            VStack(alignment: .leading, spacing: 2) {
                Text("本週總覽")
                    .font(.subheadline)
                    .fontWeight(.medium)
                    .foregroundStyle(.primary)
                Text("看看本週的任務和獎勵")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .padding()
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(Color(.systemBackground))
                .shadow(color: .black.opacity(0.05), radius: 6, y: 3)
        )
    }

    private var levelSection: some View {
        VStack(spacing: 8) {
            HStack {
                Image(systemName: child?.levelIcon ?? "leaf")
                    .foregroundStyle(Color.appSuccess)
                Text(child?.levelName ?? "")
                    .font(.subheadline)
                    .fontWeight(.medium)
                Spacer()
                Text("累計 \(child?.totalStarsEarned ?? 0) 星")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            // Progress bar
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color.appPrimary.opacity(0.2))
                        .frame(height: 12)

                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color.appPrimary)
                        .frame(width: geo.size.width * (child?.levelProgress ?? 0), height: 12)
                        .animation(.easeInOut, value: child?.levelProgress)
                }
            }
            .frame(height: 12)

            // Next level info
            if let child, let next = child.nextLevelTier {
                let remaining = max(0, next.required - child.totalStarsEarned)
                Text("還差 \(remaining) 星升級為「\(next.name)」")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding()
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(Color(.systemBackground))
                .shadow(color: .black.opacity(0.05), radius: 8, y: 4)
        )
    }

    private var statsSection: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                StatCard(
                    title: String(localized: "目前星星"),
                    value: "\(child?.currentStars ?? 0)",
                    icon: "star.fill",
                    color: .starGold
                )
                StatCard(
                    title: String(localized: "累積已獲得"),
                    value: "\(child?.totalStarsEarned ?? 0)",
                    icon: "star.circle.fill",
                    color: .appSuccess
                )
                StatCard(
                    title: String(localized: "累積已兌換"),
                    value: "\(totalStarsSpent)",
                    icon: "gift.fill",
                    color: .appPrimary
                )
            }
            HStack(spacing: 12) {
                StatCard(
                    title: String(localized: "連續天數"),
                    value: "\(child?.streakRecord?.effectiveStreak ?? 0)",
                    icon: "flame.fill",
                    color: .appSecondary
                )
                StatCard(
                    title: String(localized: "最長紀錄"),
                    value: "\(child?.streakRecord?.longestStreak ?? 0)",
                    icon: "trophy.fill",
                    color: .appPrimary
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
                    .font(.doodleTitle(19))
                    .foregroundStyle(Color.doodleInk)
                    .scribbleUnderline()
                Text("🤝")
                    .font(.system(size: 18))
            }
            Text("說好的事，做到就把星星賺回來！")
                .font(.doodleBody(13))
                .foregroundStyle(Color.doodleInkSoft)

            if agreementRecords.isEmpty {
                VStack(spacing: 6) {
                    MascotView(mood: .happy, size: 56)
                    Text("沒有新的約定，你好棒！")
                        .font(.doodleHandwrite(15))
                        .foregroundStyle(Color.doodleInkSoft)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
            } else {
                VStack(spacing: 14) {
                    ForEach(agreementRecords, id: \.id) { record in
                        AgreementRecordCard(record: record, style: .child)
                            .padding(.trailing, DoodleTokens.shadowOffset.width)
                            .padding(.bottom, DoodleTokens.shadowOffset.height)
                    }
                }
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(Color(.systemBackground))
                .shadow(color: .black.opacity(0.05), radius: 8, y: 4)
        )
    }

    private var badgesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("成就徽章")
                .font(.headline)

            let earnedIds = Set((child?.achievements ?? []).map { $0.badgeId })

            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 16) {
                ForEach(BadgeDefinition.all, id: \.id) { badge in
                    let earned = earnedIds.contains(badge.id)
                    VStack(spacing: 4) {
                        Image(systemName: badge.iconName)
                            .font(.title2)
                            .foregroundStyle(earned ? Color.appPrimary : .gray.opacity(0.3))
                        Text(badge.name)
                            .font(.caption2)
                            .foregroundStyle(earned ? .primary : .tertiary)
                    }
                }
            }
        }
        .padding()
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(Color(.systemBackground))
                .shadow(color: .black.opacity(0.05), radius: 8, y: 4)
        )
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

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(color)
            Text(value)
                .font(.title2)
                .fontWeight(.bold)
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color(.systemBackground))
                .shadow(color: .black.opacity(0.04), radius: 4, y: 2)
        )
    }
}
