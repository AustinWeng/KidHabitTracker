import SwiftUI
import SwiftData

// MARK: - 分頁

enum TravelSegment: String, CaseIterable, Identifiable {
    case map
    case timeline

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .map: return String(localized: "地圖")
        case .timeline: return String(localized: "時間軸")
        }
    }
}

// MARK: - 旅行回憶主頁（Main／Timeline／Empty artboard）

/// 家長頁「旅行回憶」獨立頁（NavigationStack 由父層提供）。
/// 頂部 DoodleSegmentedPicker「地圖／時間軸」；有旅行 → TravelMapView 或
/// TravelTimelineView；沒有 → 空狀態（星寶＋泡泡＋新增按鈕＋「怎麼運作」卡）。
/// toolbar：左返回、principal 標題、右 plus → 新增旅行 sheet。
struct TravelMemoryView: View {
    @Environment(\.modelContext) private var modelContext
    // 1.17.0 (1)：頁面內容拆成檔案下方的 struct 子 View 後，父層 body 不再直接讀 `theme`／
    // `parentStyle`／`visualStyle`／`tokens`。照舊宣告：主題色或風格切換時，這一頁本身和拆之前
    // 同一個時機重畫。
    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var parentStyle
    /// 1.17 第 5 批：B／C 的空狀態星寶角度、錯誤橫幅與卡片補位（§2.3、§5.2）。
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens
    @Environment(\.dismiss) private var dismiss
    @Query private var families: [Family]
    /// 新增旅行 sheet 要預設勾選全部小孩（1.16 PR1 起 sheet 不再拿 Family，
    /// 改由這裡從 profiles 過濾小孩傳入）。
    @Query(sort: \TravelTrip.startDate, order: .reverse) private var trips: [TravelTrip]

    @State private var segment: TravelSegment
    @State private var showAddSheet = false
    @State private var selectedPlace: TravelPlace?

    // 1.16 旅行回憶家庭共享（PR2-U）：頂部狀態列、錯誤時 push 共享詳情頁、
    // 首次進頁的一次性說明卡（N 張／約 X MB 由本機 Travel store 背景算）。
    @AppStorage(TravelShareSettings.iCloudSyncKey) private var iCloudSyncEnabled = true
    @AppStorage(TravelShareSettings.enabledKey) private var travelShareEnabled = true
    @State private var showShareDetail = false
    @State private var shareIntroStats: (count: Int, megabytes: Int)?

    #if DEBUG
    /// 截圖鉤子（-screenshotTravel=…）：強制空狀態／push 旅程詳情／開手動選地點。
    @State private var forceEmpty = false
    @State private var screenshotTrip: TravelTrip?
    @State private var showPickSheet = false
    #endif

    init(initialSegment: TravelSegment = .map) {
        _segment = State(initialValue: initialSegment)
    }

    /// 第四輪審查（體驗 nit）：Travel.store 打不開、容器工廠退到記憶體模式——這次看到的旅行是空的，
    /// 新增的也不會保存。這一頁要自己說清楚，並擋掉新增（以前只有設定頁診斷與共享狀態列看得到）。
    private var travelStoreUnavailable: Bool {
        TravelStoreHealth.of(modelContext.container) == .inMemory
    }

    private var isEmpty: Bool {
        #if DEBUG
        if forceEmpty { return true }
        #endif
        return trips.isEmpty
    }

    var body: some View {
        // 1.17.0 (1) 真機主執行緒堆疊溢位（Debug、512 KB 堆疊在 `emptyState` 的 ScrollView closure 溢位）：
        // 頁面內容與導覽列都是檔案下方的 struct 子 View。以前空狀態是 `some View` 計算屬性，整段
        // view 值與型別攤進 body 與它自己的 closure，下面每一層修飾子又各存一份；現在每一層只包著
        // 一個小 struct（幾個 let／Binding／closure），內容等 SwiftUI 另外呼叫各自的 `body` 才產生。
        // 新增區塊也要寫成 struct——`@ViewBuilder` 函式或 `some View` 計算屬性的型別一樣會攤進來。
        TravelMemoryContent(
            segment: $segment,
            trips: trips,
            families: families,
            isEmpty: isEmpty,
            travelStoreUnavailable: travelStoreUnavailable,
            onOpenShareDetail: { showShareDetail = true },
            onAdd: { showAddSheet = true },
            onSelectPlace: { place in selectedPlace = place }
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { DoodlePaperBackground() }
        .navigationTitle("旅行回憶")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .parentToolbarBackground()
        .toolbar {
            TravelMemoryToolbar(
                families: families,
                travelStoreUnavailable: travelStoreUnavailable,
                onBack: { dismiss() },
                onAdd: { showAddSheet = true }
            )
        }
        .sheet(isPresented: $showAddSheet) {
            if let family = families.primary {
                TravelTripFormSheet(
                    familyId: family.id,
                    children: TravelTripFormSheet.children(from: family.profiles ?? []),
                    onSaved: {}
                )
            }
        }
        .sheet(item: $selectedPlace) { place in
            TravelPlaceCardView(place: place)
        }
        // 1.16 旅行共享：狀態列「打開設定」→ 共享詳情頁；首次說明卡；進頁觸發同步。
        .navigationDestination(isPresented: $showShareDetail) {
            TravelShareDetailView()
        }
        .sheet(isPresented: Binding(
            get: { shareIntroStats != nil },
            set: { if !$0 { shareIntroStats = nil } }
        )) {
            if let stats = shareIntroStats {
                TravelShareIntroSheet(photoCount: stats.count, megabytes: stats.megabytes,
                                      onStart: acceptShareIntro, onLater: declineShareIntro)
            }
        }
        .task {
            await triggerTravelShareOnOpen()
        }
        .task {
            // 1.15：清掉已刪照片留下的縮圖快取（背景、只列目錄；同 DiaryListView）。
            let keys = Set(
                trips.flatMap { $0.sortedPlaces }
                    .flatMap { $0.photos ?? [] }
                    .map { TravelThumbnailCache.key(id: $0.id, updatedAt: $0.updatedAt, imageFetchedAt: $0.imageFetchedAt) }
            )
            Task.detached(priority: .utility) {
                TravelThumbnailCache.prune(keepingKeys: keys)
            }
        }
        .task(id: trips.count) {
            await retryUnresolvedGeocodes()
        }
        // 1.16：進旅行頁的家庭共享觸發只走上面 .task 的 triggerTravelShareOnOpen
        //（有說明卡／主開關守門），不另掛 onAppear poke。
        #if DEBUG
        .navigationDestination(item: $screenshotTrip) { trip in
            TravelTripDetailView(trip: trip)
        }
        .sheet(isPresented: $showPickSheet) {
            TravelPickPlaceSheet { _ in }
        }
        .onAppear(perform: applyScreenshotHook)
        #endif
    }

    // MARK: 反向地理編碼補查

    /// 離線匯入的地點會以「未命名地點」＋空國碼＋geocodeStatus .failed 存進來，
    /// 之前沒有任何重試路徑（不進國旗列、不計入「N 個國家／地區」）。這裡在主頁
    /// 出現時對 failed／pending 且有座標的地點背景補查：成功就填國碼／行政區／
    /// 市鎮，地名只在仍是「未命名地點」時才覆寫（家長改過的不動），標 .done。
    /// 走 TravelGeocoder.shared（序列＋0.6 s 節流、失敗不快取），下次再來。
    private func retryUnresolvedGeocodes() async {
        let candidates = trips.flatMap { $0.sortedPlaces }.filter {
            $0.hasCoordinate && ($0.geocodeStatus == .failed || $0.geocodeStatus == .pending)
        }
        guard !candidates.isEmpty else { return }
        let locale = TravelImportService.preferredLocale()
        var changed = false
        for place in candidates {
            guard !Task.isCancelled else { break }
            guard let info = try? await TravelGeocoder.shared.lookup(
                latitude: place.latitude, longitude: place.longitude, locale: locale
            ) else { continue }
            guard !Task.isCancelled, !place.isDeleted else { break }
            let resolvedName = info.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if place.name == TravelImportService.unnamedPlaceName, !resolvedName.isEmpty {
                place.name = resolvedName
            }
            place.countryCode = TravelPlace.normalizeCountryCode(info.countryCode)
            place.adminArea = info.adminArea
            place.locality = info.locality
            place.geocodeStatus = .done
            place.updatedAt = Date()
            place.trip?.updatedAt = Date()
            changed = true
        }
        if changed {
            do {
                try modelContext.save()
                // 1.16：補上的行政區／地名也要推給另一位家長（不等下一次不相干的 poke）。
                TravelShareEngine.poke(.localChange)
            } catch {
                modelContext.rollback()
            }
        }
    }

    // MARK: 旅行回憶家庭共享（1.16 PR2-U）

    /// 進旅行頁：還沒看過說明卡（且 iCloud 同步與共享開關都開）→ 先在背景算本機
    /// 照片張數／大小再彈一次性說明卡，「開始共享」才觸發引擎；看過了 → 直接
    /// 觸發一輪（reason .travelPageOpened，引擎自己節流）。截圖模式不觸發引擎；
    /// `-screenshotTravelShare=intro` 強制顯示說明卡（示範 12 張／約 6 MB）。
    private func triggerTravelShareOnOpen() async {
        #if DEBUG
        if let mode = TravelShareScreenshotHook.requestedMode {
            if mode == "intro" {
                shareIntroStats = (count: 12, megabytes: 6)
            }
            return
        }
        #endif
        guard !ProcessInfo.processInfo.arguments.contains("-screenshotMode") else { return }
        guard iCloudSyncEnabled, travelShareEnabled else { return }
        if TravelShareIntro.hasShown {
            await TravelShareEngine.shared.syncNow(reason: .travelPageOpened)
            return
        }
        let stats = await TravelShareIntro.localPhotoStats(container: modelContext.container)
        guard !Task.isCancelled else { return }
        shareIntroStats = (count: stats.count, megabytes: TravelShareUIText.megabytes(fromBytes: stats.bytes))
    }

    private func acceptShareIntro() {
        TravelShareIntro.hasShown = true
        shareIntroStats = nil
        // setEnabled(true) 內部已跑一輪（settingsChanged），不再多叫一次 syncNow。
        Task { await TravelShareEngine.shared.setEnabled(true) }
    }

    private func declineShareIntro() {
        TravelShareIntro.hasShown = true
        shareIntroStats = nil
        travelShareEnabled = false
        Task { await TravelShareEngine.shared.setEnabled(false) }
    }

    // MARK: 截圖鉤子

    #if DEBUG
    /// `-screenshotTravel=map|timeline|trip|place|add|pick|empty`（配 -screenshotMode）：
    /// simctl 能截圖不能點，直接呈現對應狀態。`-screenshotTravelIndex=N` 可選
    /// 第 N 趟（0 起、依 startDate 降冪；預設 0）給 trip／place 用。
    /// 1.16：`-screenshotTravelShare=waiting|syncing|error` 撥共享狀態列
    /// （TravelShareScreenshotHook），與 -screenshotTravel 可並用。
    private func applyScreenshotHook() {
        let args = ProcessInfo.processInfo.arguments
        TravelShareScreenshotHook.applyIfRequested()
        guard args.contains("-screenshotMode"),
              let raw = args.first(where: { $0.hasPrefix("-screenshotTravel=") }) else { return }
        let mode = String(raw.dropFirst("-screenshotTravel=".count))
        let index = args
            .first(where: { $0.hasPrefix("-screenshotTravelIndex=") })
            .flatMap { Int($0.dropFirst("-screenshotTravelIndex=".count)) } ?? 0
        let targetTrip = trips.indices.contains(index) ? trips[index] : trips.first
        switch mode {
        case "timeline":
            segment = .timeline
        case "empty":
            forceEmpty = true
        case "trip":
            segment = .timeline
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                screenshotTrip = targetTrip
            }
        case "place":
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                selectedPlace = targetTrip?.sortedPlaces.first
            }
        case "add":
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                showAddSheet = true
            }
        case "pick":
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                showPickSheet = true
            }
        default:
            segment = .map
        }
    }
    #endif
}

// MARK: - 旅行回憶頁的區塊（1.17.0 (1)：從 TravelMemoryView 的 body／計算屬性拆成 struct 子 View）
//
// 真機主執行緒只有 1 MB。以前空狀態是 `some View` 計算屬性、錯誤橫幅直接寫在 body 的 VStack 裡，
// 外層 closure 要把整段 view 值放在自己的堆疊上，型別也深到 Swift runtime 第一次實例化時遞迴很多層
//（Debug、512 KB 堆疊在 `emptyState` 的 ScrollView closure 溢位）。拆成 nominal struct 後，外層只存
// 這些 struct 的輸入值，內容等 SwiftUI 另外呼叫各自的 `body` 時才在另一個 frame 產生。
// 畫面逐像素照舊：view 程式碼原樣搬過來，只把讀父層狀態的地方改成輸入值。

/// 頁面內容：分頁切換、共享狀態列、Travel.store 打不開的橫幅，以及空狀態或地圖／時間軸。
/// `.frame`、紙張底色、導覽列、sheet 與 task 都還掛在父層 `TravelMemoryView`。
private struct TravelMemoryContent: View {
    @Binding var segment: TravelSegment
    /// 父層的 `@Query trips`（依 startDate 降冪）。
    let trips: [TravelTrip]
    /// 父層的 `@Query families`（空狀態「新增旅行」的停用條件）。
    let families: [Family]
    /// 父層的 `isEmpty`（DEBUG `-screenshotTravel=empty` 會強制為 true）。
    let isEmpty: Bool
    /// 父層的 `travelStoreUnavailable`（Travel.store 退到記憶體模式）。
    let travelStoreUnavailable: Bool
    /// 共享狀態列「打開設定」→ 父層 push 共享詳情頁。
    let onOpenShareDetail: () -> Void
    /// 空狀態「新增旅行」→ 父層開新增旅行 sheet。
    let onAdd: () -> Void
    /// 地圖點單一圖釘 → 父層開地點卡 sheet。
    let onSelectPlace: (TravelPlace) -> Void

    var body: some View {
        VStack(spacing: 14) {
            DoodleSegmentedPicker(
                options: TravelSegment.allCases.map { ($0, $0.displayName) },
                selection: $segment
            )
            .padding(.horizontal, 20)
            .padding(.top, 12)

            // 1.16：共享狀態列（只在等待建立者／同步中／錯誤時出現）。
            TravelShareStatusBar {
                onOpenShareDetail()
            }
            .padding(.horizontal, 20)

            if travelStoreUnavailable {
                TravelStoreUnavailableBanner()
            }

            if isEmpty {
                TravelEmptyState(
                    families: families,
                    travelStoreUnavailable: travelStoreUnavailable,
                    onAdd: onAdd
                )
            } else {
                TravelTripsSection(segment: segment, trips: trips, onSelectPlace: onSelectPlace)
            }
        }
    }
}

/// 第四輪審查（體驗 nit）：Travel.store 打不開、退到記憶體模式時，頁面本身的提示橫幅。
private struct TravelStoreUnavailableBanner: View {
    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    var body: some View {
        if parentStyle != .classic && !visualStyle.isLegacyLook {
            // 1.17 B／C：§1 危險色組的橫幅（B 淡粉＋白邊、C 淡粉＋淡粉邊），墨色字。
            Label {
                Text("旅行資料暫時無法開啟，這次新增的內容不會保存，請重新開啟 App。")
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(tokens.dangerText)
            }
            .font(.styleBody(visualStyle == .candy ? 14 : 13))
            .foregroundStyle(tokens.ink)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .doodleCardStyle(
                background: tokens.dangerFill,
                cornerRadius: tokens.bannerRadius,
                border: visualStyle == .candy ? nil : tokens.dangerBorder
            )
            .padding(.horizontal, 20)
        } else {
            Label {
                Text("旅行資料暫時無法開啟，這次新增的內容不會保存，請重新開啟 App。")
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
            }
            .font(.footnote)
            .foregroundStyle(.primary)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.appDangerFill.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal, 20)
        }
    }
}

/// 有旅行時的內容：地圖分頁（左右 20、底 8 的內距）或時間軸分頁。
private struct TravelTripsSection: View {
    let segment: TravelSegment
    let trips: [TravelTrip]
    /// 地圖點單一圖釘 → 父層開地點卡 sheet。
    let onSelectPlace: (TravelPlace) -> Void

    var body: some View {
        switch segment {
        case .map:
            TravelMapView(trips: trips) { place in
                onSelectPlace(place)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 8)
        case .timeline:
            TravelTimelineView(trips: trips)
        }
    }
}

// MARK: 空狀態（Empty artboard）

private struct TravelEmptyState: View {
    /// 父層的 `@Query families`（還沒有家庭就不能新增）。
    let families: [Family]
    /// 父層的 `travelStoreUnavailable`（新增的也不會保存，一起擋）。
    let travelStoreUnavailable: Bool
    /// 「新增旅行」→ 父層開新增旅行 sheet。
    let onAdd: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                TravelEmptyIntroCard(
                    families: families,
                    travelStoreUnavailable: travelStoreUnavailable,
                    onAdd: onAdd
                )

                TravelHowItWorksCard()
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
        }
    }
}

/// 空狀態上半：星寶＋泡泡＋說明＋「新增旅行」按鈕（cream 卡）。
private struct TravelEmptyIntroCard: View {
    let families: [Family]
    let travelStoreUnavailable: Bool
    let onAdd: () -> Void

    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.visualStyle) private var visualStyle

    var body: some View {
        VStack(spacing: 12) {
            // §2.3：B 星寶留 −6°～−8° 的小角度，C 不轉。
            MascotView(mood: .thinking, size: 72)
                .rotationEffect(.degrees(visualStyle == .storybook && parentStyle != .classic ? 0 : -7))
            DoodleSpeechBubble {
                Text("還沒有旅行回憶！")
                    .parentFont(.doodleHandwrite(17))
                    .parentInk()
            }
            Text("選幾張旅行照片，我會幫你找出去過的地方。")
                .parentFont(.doodleBody(14))
                .parentInkSoft()
                .multilineTextAlignment(.center)
                .frame(maxWidth: 260)
            Button {
                onAdd()
            } label: {
                Label("新增旅行", systemImage: "plus")
                    .parentFont(.doodleHandwrite(17))
            }
            .disabled(travelStoreUnavailable)
            .buttonStyle(.doodle(.primary))
            .disabled(families.isEmpty)
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(16)
        .doodleCardStyle(background: theme.cream)
        .doodleShadowOffsetPadding()
    }
}

/// 空狀態下半：「怎麼運作」三步驟（paper 卡）。
private struct TravelHowItWorksCard: View {
    @Environment(\.doodleTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("怎麼運作")
                .parentFont(.doodleTitle(18))
                .parentInk()
            TravelHowRow(icon: "photo.on.rectangle", title: "選幾張旅行照片", subtitle: "不需要相簿或定位權限")
            DoodleDashedLine()
            TravelHowRow(icon: "mappin.and.ellipse", title: "星寶從照片找出去過的地方", subtitle: "沒有位置的照片可以手動選")
            DoodleDashedLine()
            TravelHowRow(icon: "checkmark.seal", title: "每個地方蓋一枚回憶章", subtitle: "記下孩子那時候幾歲")
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle(background: theme.paper)
        .doodleShadowOffsetPadding()
    }
}

/// 「怎麼運作」的一列：圖示徽章＋標題＋副標。
private struct TravelHowRow: View {
    let icon: String
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey

    @Environment(\.doodleTheme) private var theme

    var body: some View {
        HStack(spacing: 12) {
            DoodleIconBadge(systemName: icon, tint: theme.ink, fill: theme.creamDeep)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .parentFont(.doodleHandwrite(16))
                    .parentInk()
                Text(subtitle)
                    .parentFont(.doodleBody(13))
                    .parentInkSoft()
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
    }
}

// MARK: 導覽列

/// 導覽列：左返回、principal 標題、右 plus → 新增旅行 sheet。拆成 `ToolbarContent` struct，
/// 父層 body 裡 `.toolbar` 之後的每一層修飾子就不必各存一份兩顆圓鈕的完整值。
private struct TravelMemoryToolbar: ToolbarContent {
    /// 父層的 `@Query families`（還沒有家庭就不能新增）。
    let families: [Family]
    /// 父層的 `travelStoreUnavailable`（新增的也不會保存，一起擋）。
    let travelStoreUnavailable: Bool
    /// 父層的 `dismiss()`。
    let onBack: () -> Void
    /// 父層開新增旅行 sheet。
    let onAdd: () -> Void

    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            DoodleNavCircleButton(systemName: "chevron.left", accessibility: String(localized: "返回")) {
                onBack()
            }
        }
        ToolbarItem(placement: .principal) {
            Text("旅行回憶")
                .parentFont(.doodleTitle(20))
                .parentInk()
        }
        ToolbarItem(placement: .primaryAction) {
            DoodleNavCircleButton(systemName: "plus", accessibility: String(localized: "新增旅行")) {
                onAdd()
            }
            .disabled(families.isEmpty || travelStoreUnavailable)
            // 1.17：B／C 由圓鈕自己畫實色停用樣式，40% 半透明只留給經典簡約。
            .classicDisabledOpacity(families.isEmpty || travelStoreUnavailable, 0.4)
        }
    }
}

// MARK: - 文案／日期 helper（旅行回憶各頁共用）

enum TravelText {
    /// 「2026年8月8日 – 8月10日」；同一天只寫一次；跨年結束日也帶年。
    static func dateRange(_ start: Date, _ end: Date, calendar: Calendar = .current) -> String {
        let startText = start.formatted(.dateTime.year().month().day())
        if calendar.isDate(start, inSameDayAs: end) { return startText }
        let sameYear = calendar.component(.year, from: start) == calendar.component(.year, from: end)
        let endText = sameYear
            ? end.formatted(.dateTime.month().day())
            : end.formatted(.dateTime.year().month().day())
        return "\(startText) – \(endText)"
    }

    /// 「2026年9月」
    static func monthYear(_ date: Date) -> String {
        date.formatted(.dateTime.year().month())
    }

    /// 「7月21日」
    static func monthDay(_ date: Date) -> String {
        date.formatted(.dateTime.month().day())
    }

    /// 回憶章上的日期「2025.07.21」（固定阿拉伯數字）。
    static func stampDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy.MM.dd"
        return formatter.string(from: date)
    }

    /// 「最近一趟：回阿嬤家・2026年9月」（依 startDate 最新的一趟）。
    static func recentTripLine(in trips: [TravelTrip]) -> String? {
        guard let latest = trips.max(by: { $0.startDate < $1.startDate }) else { return nil }
        return String(localized: "最近一趟：\(latest.title)・\(monthYear(latest.startDate))")
    }

    /// 去過的國家（依旅行順序去重）。
    static func countryCodes(in trips: [TravelTrip]) -> [String] {
        var seen = Set<String>()
        return trips.flatMap(\.countryCodes).filter { seen.insert($0).inserted }
    }

    /// 「沖繩縣 本部町」：一級行政區＋市鎮都有就並列，否則退回 displayRegion。
    static func regionLine(for place: TravelPlace) -> String {
        let admin = place.adminArea.trimmingCharacters(in: .whitespaces)
        let local = place.locality.trimmingCharacters(in: .whitespaces)
        if !admin.isEmpty, !local.isEmpty, admin != local {
            return "\(admin) \(local)"
        }
        return place.displayRegion
    }

    /// 最多地點所在的一級行政區（同數時取字串較大者，穩定）；都沒有回 nil。
    /// 旅程詳情的地區貼紙與地圖群集圖釘的 VoiceOver 標籤共用。
    static func dominantAdminArea(in places: [TravelPlace]) -> String? {
        var counts: [String: Int] = [:]
        for place in places where !place.adminArea.isEmpty {
            counts[place.adminArea, default: 0] += 1
        }
        return counts.max { a, b in a.value == b.value ? a.key > b.key : a.value < b.value }?.key
    }
}
