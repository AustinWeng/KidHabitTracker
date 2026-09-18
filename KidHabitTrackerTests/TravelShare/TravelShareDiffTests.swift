import XCTest
@testable import KidHabitTracker

/// 1.16 PR2：Diff 純函數——push 差異（stamps）、pull 套用規則（刪除永遠贏、updatedAt
/// 新者贏、版本閘門、照片 asset 佇列）、serverRecordChanged 仲裁、分批。
final class TravelShareDiffTests: XCTestCase {

    private let base = Date(timeIntervalSinceReferenceDate: 780_000_000)

    private func trip(_ id: String = UUID().uuidString, updatedAt: Date? = nil, schemaVersion: Int = TravelShareSchema.version, title: String = "旅行") -> TravelTripDTO {
        TravelTripDTO(
            id: id, familyCode: "TEST123456", title: title, startDate: base, endDate: base, note: "",
            participantIds: "", coverPhotoId: nil, createdAt: base, updatedAt: updatedAt ?? base, schemaVersion: schemaVersion
        )
    }

    private func place(_ id: String = UUID().uuidString, tripId: String, updatedAt: Date? = nil) -> TravelPlaceDTO {
        TravelPlaceDTO(
            id: id, tripId: tripId, name: "地點", countryCode: "JP", adminArea: "", locality: "",
            latitude: 0, longitude: 0, hasCoordinate: false, visitedAt: base, sortOrder: 0, geocodeStatus: "done",
            firstTags: "", quote: "", createdAt: base, updatedAt: updatedAt ?? base, schemaVersion: TravelShareSchema.version
        )
    }

    private func photo(_ id: String = UUID().uuidString, placeId: String, hasImage: Bool, updatedAt: Date? = nil) -> TravelPhotoDTO {
        TravelPhotoDTO(
            id: id, placeId: placeId, hasImage: hasImage, assetFileURL: nil, takenAt: nil, latitude: nil, longitude: nil,
            sortOrder: 0, createdAt: base, updatedAt: updatedAt ?? base, schemaVersion: TravelShareSchema.version
        )
    }

    // MARK: push

    func testPushPlanUpsertsNewAndNewerAndSkipsUnchanged() {
        let fresh = trip("fresh")
        let unchanged = trip("unchanged", updatedAt: base)
        let edited = trip("edited", updatedAt: base.addingTimeInterval(10))
        let withinTolerance = trip("tolerance", updatedAt: base.addingTimeInterval(0.0005))
        var state = TravelShareState()
        state.markPushed(id: "unchanged", type: "TravelTrip", updatedAt: base)
        state.markPushed(id: "edited", type: "TravelTrip", updatedAt: base)
        state.markPushed(id: "tolerance", type: "TravelTrip", updatedAt: base)
        let local = TravelShareLocalSnapshot(trips: [fresh, unchanged, edited, withinTolerance])

        let plan = TravelShareDiff.pushPlan(local: local, state: state)
        XCTAssertEqual(plan.upserts.map(\.id), ["fresh", "edited"])
        XCTAssertTrue(plan.deletes.isEmpty)
    }

    func testPushPlanDeletesWhatStampsHaveButLocalLacksPlusPendingDeletes() {
        var state = TravelShareState()
        state.markPushed(id: "gone-trip", type: "TravelTrip", updatedAt: base)
        state.markPushed(id: "gone-photo", type: "TravelPhoto", updatedAt: base)
        state.markPushed(id: "still-here", type: "TravelTrip", updatedAt: base)
        state.pendingDeletes["earlier-failed"] = "TravelPlace"
        // 前一輪 pendingDelete 但本機又出現了（重生）→ 不刪
        state.pendingDeletes["revived"] = "TravelTrip"
        let local = TravelShareLocalSnapshot(trips: [trip("still-here"), trip("revived", updatedAt: base.addingTimeInterval(5))])

        let plan = TravelShareDiff.pushPlan(local: local, state: state)
        XCTAssertEqual(
            plan.deletes,
            [
                TravelShareDeletion(id: "earlier-failed", recordType: "TravelPlace"),
                TravelShareDeletion(id: "gone-photo", recordType: "TravelPhoto"),
                TravelShareDeletion(id: "gone-trip", recordType: "TravelTrip"),
            ]
        )
        XCTAssertEqual(plan.upserts.map(\.id), ["revived"])
    }

    func testPushPlanOrdersTripsPlacesPhotos() {
        let t = trip("t")
        let p = place("p", tripId: "t")
        let ph = photo("ph", placeId: "p", hasImage: true)
        let local = TravelShareLocalSnapshot(trips: [t], places: [p], photos: [ph])
        let plan = TravelShareDiff.pushPlan(local: local, state: TravelShareState())
        XCTAssertEqual(plan.upserts.map(\.recordType), ["TravelTrip", "TravelPlace", "TravelPhoto"])
    }

    // MARK: pull

    func testPullPlanNewerRemoteWinsEqualOrOlderKeepsLocal() {
        let localTrip = trip("t", updatedAt: base.addingTimeInterval(100), title: "本機")
        let local = TravelShareLocalSnapshot(trips: [localTrip])
        let older = trip("t", updatedAt: base, title: "舊")
        let equal = trip("t", updatedAt: base.addingTimeInterval(100), title: "同時")
        let newer = trip("t", updatedAt: base.addingTimeInterval(200), title: "新")
        let brandNew = trip("n", updatedAt: base, title: "本機沒有")

        XCTAssertTrue(TravelShareDiff.pullPlan(local: local, remote: [.trip(older)], deletions: []).upserts.isEmpty)
        XCTAssertTrue(TravelShareDiff.pullPlan(local: local, remote: [.trip(equal)], deletions: []).upserts.isEmpty)
        XCTAssertEqual(TravelShareDiff.pullPlan(local: local, remote: [.trip(newer)], deletions: []).upserts, [.trip(newer)])
        XCTAssertEqual(TravelShareDiff.pullPlan(local: local, remote: [.trip(brandNew)], deletions: []).upserts, [.trip(brandNew)])
    }

    func testPullPlanDeletionAlwaysWinsEvenOverNewerUpsertInSameBatch() {
        let local = TravelShareLocalSnapshot(trips: [trip("t", updatedAt: base)])
        let newer = trip("t", updatedAt: base.addingTimeInterval(999))
        let plan = TravelShareDiff.pullPlan(
            local: local, remote: [.trip(newer)],
            deletions: [TravelShareDeletion(id: "t", recordType: "TravelTrip")]
        )
        XCTAssertTrue(plan.upserts.isEmpty)
        XCTAssertEqual(plan.deletes, [TravelShareDeletion(id: "t", recordType: "TravelTrip")])
        // 本機沒有的刪除也照傳（apply 忽略缺席者）
        let plan2 = TravelShareDiff.pullPlan(local: local, remote: [], deletions: [TravelShareDeletion(id: "ghost", recordType: "TravelPlace")])
        XCTAssertEqual(plan2.deletes.map(\.id), ["ghost"])
    }

    func testPullPlanIgnoresNewerSchemaWithoutTouchingLocal() {
        let local = TravelShareLocalSnapshot(trips: [trip("t", updatedAt: base)])
        let future = trip("t", updatedAt: base.addingTimeInterval(999), schemaVersion: TravelShareSchema.version + 1)
        let futureNew = trip("f", schemaVersion: TravelShareSchema.version + 5)
        let plan = TravelShareDiff.pullPlan(local: local, remote: [.trip(future), .trip(futureNew)], deletions: [])
        XCTAssertTrue(plan.upserts.isEmpty)
        XCTAssertTrue(plan.deletes.isEmpty)
        XCTAssertEqual(plan.ignoredNewerSchema, ["t", "f"])
    }

    func testPullPlanQueuesAssetDownloadsOnlyWhenRemoteHasImageAndLocalDoesNot() {
        let localWithImage = photo("has", placeId: "p", hasImage: true, updatedAt: base.addingTimeInterval(50))
        let localWithout = photo("missing", placeId: "p", hasImage: false, updatedAt: base.addingTimeInterval(50))
        let local = TravelShareLocalSnapshot(photos: [localWithImage, localWithout])
        let remote: [TravelShareRecordDTO] = [
            .photo(photo("has", placeId: "p", hasImage: true, updatedAt: base)),          // 本機已有 → 不排
            .photo(photo("missing", placeId: "p", hasImage: true, updatedAt: base)),      // 本機沒有 bytes → 排（即使記錄本身不用 upsert）
            .photo(photo("new", placeId: "p", hasImage: true)),                           // 新照片 → upsert＋排
            .photo(photo("new-noimage", placeId: "p", hasImage: false)),                  // 雲端也沒照片 → 不排
        ]
        let plan = TravelShareDiff.pullPlan(local: local, remote: remote, deletions: [])
        XCTAssertEqual(plan.assetDownloads, ["missing", "new"])
        XCTAssertEqual(plan.upserts.map(\.id), ["new", "new-noimage"])
    }

    func testPullPlanOrdersTripsPlacesPhotos() {
        let remote: [TravelShareRecordDTO] = [
            .photo(photo("ph", placeId: "p", hasImage: false)),
            .place(place("p", tripId: "t")),
            .trip(trip("t")),
        ]
        let plan = TravelShareDiff.pullPlan(local: TravelShareLocalSnapshot(), remote: remote, deletions: [])
        XCTAssertEqual(plan.upserts.map(\.id), ["t", "p", "ph"])
    }

    // MARK: 仲裁

    func testArbitrate() {
        let local = TravelShareRecordDTO.trip(trip("t", updatedAt: base.addingTimeInterval(10)))
        XCTAssertEqual(TravelShareDiff.arbitrate(local: local, server: .trip(trip("t", updatedAt: base.addingTimeInterval(20)))), .applyServer)
        XCTAssertEqual(TravelShareDiff.arbitrate(local: local, server: .trip(trip("t", updatedAt: base))), .overwriteServer)
        XCTAssertEqual(TravelShareDiff.arbitrate(local: local, server: .trip(trip("t", updatedAt: base.addingTimeInterval(10)))), .alreadyInSync, "容差內相等＝已同步：只對齊 stamp，不覆寫、不重傳")
        XCTAssertEqual(TravelShareDiff.arbitrate(local: local, server: .trip(trip("t", updatedAt: base.addingTimeInterval(10.0005)))), .alreadyInSync)
        XCTAssertEqual(
            TravelShareDiff.arbitrate(local: local, server: .trip(trip("t", updatedAt: base.addingTimeInterval(999), schemaVersion: TravelShareSchema.version + 1))),
            .ignoreNewerSchema
        )
    }

    // MARK: 分批

    func testBatchesSplitMetadataAndPhotosSeparately() {
        var records: [TravelShareRecordDTO] = (0..<5).map { .trip(trip("t\($0)")) }
        records += (0..<23).map { .photo(photo("ph\($0)", placeId: "p", hasImage: true)) }
        let batches = TravelShareDiff.batches(records, recordBatch: 3, photoBatch: 10)
        XCTAssertEqual(batches.map(\.count), [3, 2, 10, 10, 3])
        XCTAssertTrue(batches[0].allSatisfy { if case .trip = $0 { return true } else { return false } })
        XCTAssertTrue(batches[2].allSatisfy { if case .photo = $0 { return true } else { return false } })
        XCTAssertTrue(TravelShareDiff.batches([]).isEmpty)
    }

    // MARK: 1.16 修正：inSync／全量重抓的刪除／metadata-only 照片／張數

    func testPullPlanReportsEqualRecordsAsInSync() {
        let same = trip("t", updatedAt: base)
        let newerLocal = trip("n", updatedAt: base.addingTimeInterval(5))
        let local = TravelShareLocalSnapshot(trips: [same, newerLocal])
        let remote: [TravelShareRecordDTO] = [
            .trip(trip("t", updatedAt: base.addingTimeInterval(0.0005), title: "遠端同版")),
            .trip(trip("n", updatedAt: base)),   // 本機較新：不套用、也不算 inSync（push 時仲裁）
            .trip(trip("x", updatedAt: base)),   // 本機沒有：套用
        ]
        let plan = TravelShareDiff.pullPlan(local: local, remote: remote, deletions: [])
        XCTAssertEqual(plan.upserts.map(\.id), ["x"])
        XCTAssertEqual(plan.inSync.map(\.id), ["t"])
    }

    func testFullFetchDeletionsOnlyForStampedRecordsMissingRemotely() {
        var state = TravelShareState()
        state.markPushed(id: "gone", type: "TravelPlace", updatedAt: base)
        state.markPushed(id: "still", type: "TravelTrip", updatedAt: base)
        let remote: [TravelShareRecordDTO] = [.trip(trip("still"))]
        let deletions = TravelShareDiff.fullFetchDeletions(state: state, remote: remote)
        XCTAssertEqual(deletions, [TravelShareDeletion(id: "gone", recordType: "TravelPlace")])
        // 沒 stamp 的本機新記錄不會被當成遠端刪除
        let fresh = TravelShareDiff.fullFetchDeletions(state: TravelShareState(), remote: [])
        XCTAssertTrue(fresh.isEmpty)
    }

    func testPushPlanDefersMetadataOnlyPhotoPulledFromCloud() {
        var state = TravelShareState()
        // 從雲端拉下來、asset 還沒下載：有 stamp、hasImage=false
        state.markPushed(id: "cloud", type: "TravelPhoto", updatedAt: base)
        let edited = photo("cloud", placeId: "p", hasImage: false, updatedAt: base.addingTimeInterval(30))
        // 本機自己的舊照片沒 bytes（沒 stamp）：照舊只推 metadata
        let legacy = photo("legacy", placeId: "p", hasImage: false)
        let plan = TravelShareDiff.pushPlan(local: TravelShareLocalSnapshot(photos: [edited, legacy]), state: state)
        XCTAssertEqual(plan.upserts.map(\.id), ["legacy"], "asset 未到的雲端照片先不推，免得把 hasImage=false 蓋上去")
        XCTAssertTrue(plan.deletes.isEmpty, "被延後的照片不算「本機沒有」")
    }

    func testPhotoCountCountsOnlyPhotoRecords() {
        let records: [TravelShareRecordDTO] = [
            .trip(trip("t")), .place(place("p", tripId: "t")),
            .photo(photo("a", placeId: "p", hasImage: true)), .photo(photo("b", placeId: "p", hasImage: false)),
        ]
        XCTAssertEqual(TravelShareDiff.photoCount(records), 2)
        XCTAssertEqual(TravelShareDiff.photoCount([]), 0)
    }
}
