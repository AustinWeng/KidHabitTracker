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

    /// 封面：coverPhotoId 指到的照片；沒設就用第一個有照片的地點的第一張。
    private var coverPhoto: TravelPhoto? {
        let places = trip.sortedPlaces
        let allPhotos = places.flatMap(\.sortedPhotos)
        if let coverID = trip.coverPhotoId,
           let photo = allPhotos.first(where: { $0.id == coverID }) {
            return photo
        }
        return allPhotos.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            cover
            Text(trip.title)
                .parentFont(.doodleTitle(18))
                .parentInk()
                .lineLimit(2)
            Text(TravelText.dateRange(trip.startDate, trip.endDate))
                .parentFont(.doodleBody(13))
                .parentInkSoft()
            HStack(spacing: 10) {
                DoodleStickerChip(
                    text: String(localized: "\(trip.placeCount) 個地方"),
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
    }

    private var cover: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return TravelPhotoThumbnail(
            photoID: coverPhoto?.id,
            updatedAt: coverPhoto?.updatedAt,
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
