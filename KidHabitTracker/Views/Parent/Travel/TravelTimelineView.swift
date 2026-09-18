import SwiftUI
import SwiftData

/// 1.15 旅行回憶：時間軸分頁（Timeline artboard）—— 一趟旅行一張卡
/// （封面縮圖、標題、日期區間、地點數貼紙、參加的孩子頭像疊排、chevron），
/// 點卡 → 旅程詳情。卡片依序 paper／cream 交錯。
struct TravelTimelineView: View {
    /// 依 startDate 降冪（呼叫端的 @Query 已排好）。
    let trips: [TravelTrip]

    @Environment(\.doodleTheme) private var theme
    @Query private var allProfiles: [UserProfile]

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 14) {
                ForEach(Array(trips.enumerated()), id: \.element.id) { index, trip in
                    NavigationLink {
                        TravelTripDetailView(trip: trip)
                    } label: {
                        TravelTripCard(
                            trip: trip,
                            participants: trip.participantProfiles(from: allProfiles),
                            background: index.isMultiple(of: 2) ? theme.paper : theme.cream
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            // iPad 橫向：卡片限寬 600 置中，封面不會變成 11:1 細長條。
            .frame(maxWidth: 600)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
        }
    }
}

// MARK: - 旅程卡

private struct TravelTripCard: View {
    let trip: TravelTrip
    let participants: [UserProfile]
    let background: Color

    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.modelContext) private var modelContext

    /// 封面照片（id＋updatedAt 當縮圖 key）；在 task 裡用單筆 fetch 算，
    /// body 不再 `sortedPlaces.flatMap(\.sortedPhotos)` 把整趟照片列 fault 進主 context。
    @State private var cover: CoverRef?

    private struct CoverRef: Equatable {
        let id: UUID
        let updatedAt: Date
        let imageFetchedAt: Date?
    }

    /// coverPhotoId（存檔時就寫好）或 trip 改過 → 重新解析封面。
    private var coverKey: String {
        "\(trip.coverPhotoId?.uuidString ?? "-")-\(Int(trip.updatedAt.timeIntervalSince1970))"
    }

    /// coverPhotoId 指到的照片 → 找不到（地點被刪／舊資料沒設）就退回這趟
    /// sortOrder／takenAt 最前的一張（fetchLimit 1，不 fault 整批）。
    private func resolveCover() -> CoverRef? {
        if let coverID = trip.coverPhotoId {
            var byID = FetchDescriptor<TravelPhoto>(predicate: #Predicate { $0.id == coverID })
            byID.fetchLimit = 1
            if let photo = try? modelContext.fetch(byID).first {
                return CoverRef(id: photo.id, updatedAt: photo.updatedAt, imageFetchedAt: photo.imageFetchedAt)
            }
        }
        let tripID = trip.id
        var fallback = FetchDescriptor<TravelPhoto>(
            predicate: #Predicate { $0.place?.trip?.id == tripID },
            sortBy: [SortDescriptor(\.sortOrder), SortDescriptor(\.takenAt)]
        )
        fallback.fetchLimit = 1
        guard let photo = try? modelContext.fetch(fallback).first else { return nil }
        return CoverRef(id: photo.id, updatedAt: photo.updatedAt, imageFetchedAt: photo.imageFetchedAt)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            coverView
            Text(trip.title)
                .parentFont(.doodleTitle(18))
                .parentInk()
                .lineLimit(2)
            Text(TravelText.dateRange(trip.startDate, trip.endDate))
                .parentFont(.doodleBody(13))
                .parentInkSoft()
            HStack(spacing: 10) {
                // 地點全刪光旅程仍保留：貼紙改寫「還沒有地點」而不是「0 個地方」。
                DoodleStickerChip(
                    text: trip.placeCount == 0
                        ? String(localized: "還沒有地點")
                        : String(localized: "\(trip.placeCount) 個地方"),
                    fill: theme.blue,
                    textColor: theme.ink,
                    tilt: -1.2,
                    font: .doodleHandwrite(13)
                )
                if !participants.isEmpty {
                    participantAvatars
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
                    .parentInkSoft(0.7)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .doodleCardStyle(background: background)
        .padding(.trailing, DoodleTokens.shadowOffset.width)
        .padding(.bottom, DoodleTokens.shadowOffset.height)
        .accessibilityElement(children: .combine)
        .task(id: coverKey) {
            cover = resolveCover()
        }
    }

    private var coverView: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return TravelPhotoThumbnail(
            photoID: cover?.id,
            updatedAt: cover?.updatedAt,
            imageFetchedAt: cover?.imageFetchedAt,
            placeholder: theme.creamDeep
        )
        .frame(height: 100)
        .frame(maxWidth: .infinity)
        .clipShape(shape)
        .overlay(shape.stroke(theme.ink, lineWidth: parentStyle == .classic ? 0 : 2.5))
        .accessibilityHidden(true)
    }

    /// 參加的孩子：24pt 頭像疊排（-6pt），外圈 2pt 紙色分隔。
    private var participantAvatars: some View {
        HStack(spacing: -6) {
            ForEach(participants, id: \.id) { child in
                AvatarView(
                    name: child.name,
                    iconName: child.avatarName,
                    size: 24,
                    showLabel: false,
                    imageData: child.avatarImageData
                )
                .overlay(Circle().stroke(background, lineWidth: 2))
                .accessibilityLabel(child.name)
            }
        }
    }
}
