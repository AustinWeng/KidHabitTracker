import XCTest
import SwiftData
@testable import KidHabitTracker

/// Unit tests for the 1.11 voice-diary model (DiaryEntry): CRUD, the
/// mood raw-string ↔ enum round-trip, the three photo slots (+ `photos`
/// convenience view), and cascade deletion when the child is removed.
/// In-memory SwiftData store, no CloudKit.
@MainActor
final class DiaryEntryTests: XCTestCase {

    private func makeInMemoryContainer() throws -> ModelContainer {
        let schema = Schema([
            Family.self, UserProfile.self, TaskTemplate.self,
            TaskAssignment.self, TaskInstance.self, Reward.self,
            RewardRedemption.self, StreakRecord.self, Achievement.self,
            LevelDefinition.self, GrowthRecord.self, PenaltyRecord.self,
            DiaryEntry.self,
            TravelTrip.self, TravelPlace.self, TravelPhoto.self,
        ])
        let config = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        return try ModelContainer(for: schema, configurations: [config])
    }

    private func makeChild(in context: ModelContext) -> UserProfile {
        let family = Family(name: "測試家庭", parentPIN: "0000")
        context.insert(family)
        let child = UserProfile(family: family, name: "阿倢", role: .child, avatarName: "face.smiling")
        context.insert(child)
        return child
    }

    // MARK: CRUD

    func testInsertFetchUpdateDelete() throws {
        let container = try makeInMemoryContainer()
        let context = ModelContext(container)
        let child = makeChild(in: context)

        let entry = DiaryEntry(
            child: child,
            text: "今天玩了溜滑梯",
            mood: .happy,
            audioData: Data([0x01, 0x02, 0x03]),
            audioDuration: 41
        )
        context.insert(entry)
        try context.save()

        // Fetch
        let fetched = try context.fetch(FetchDescriptor<DiaryEntry>())
        XCTAssertEqual(fetched.count, 1)
        XCTAssertEqual(fetched[0].text, "今天玩了溜滑梯")
        XCTAssertEqual(fetched[0].mood, "happy")
        XCTAssertEqual(fetched[0].audioDuration, 41)
        XCTAssertEqual(fetched[0].audioData, Data([0x01, 0x02, 0x03]))
        XCTAssertEqual(fetched[0].child?.id, child.id)

        // Inverse relationship reaches the entry from the child.
        XCTAssertEqual(child.diaryEntries?.count, 1)

        // Update
        fetched[0].text = "改過的日記"
        fetched[0].updatedAt = Date()
        try context.save()
        let updated = try context.fetch(FetchDescriptor<DiaryEntry>())
        XCTAssertEqual(updated[0].text, "改過的日記")

        // Delete
        context.delete(updated[0])
        try context.save()
        XCTAssertEqual(try context.fetch(FetchDescriptor<DiaryEntry>()).count, 0)
    }

    // MARK: mood round-trip

    func testMoodKindRoundTrip() throws {
        let entry = DiaryEntry(child: nil)

        // 沒選心情：空字串 ↔ nil
        XCTAssertEqual(entry.mood, "")
        XCTAssertNil(entry.moodKind)

        for mood in DiaryMood.allCases {
            entry.moodKind = mood
            XCTAssertEqual(entry.mood, mood.rawValue)
            XCTAssertEqual(entry.moodKind, mood)
        }

        // 清掉心情回到空字串
        entry.moodKind = nil
        XCTAssertEqual(entry.mood, "")

        // 未來新值不炸：讀成 nil（同 PenaltyRecord raw-string 慣例）
        entry.mood = "some-future-mood"
        XCTAssertNil(entry.moodKind)
    }

    func testMoodMascotMapping() {
        // 6 款臉譜：5 心情各有對應臉、不共用（listening 是第 6 款，
        // 錄音頁直接用，不在 DiaryMood 裡）。
        XCTAssertEqual(DiaryMood.happy.mascotMood, .moodHappy)
        XCTAssertEqual(DiaryMood.okay.mascotMood, .moodOkay)
        XCTAssertEqual(DiaryMood.sad.mascotMood, .moodSad)
        XCTAssertEqual(DiaryMood.angry.mascotMood, .moodAngry)
        XCTAssertEqual(DiaryMood.sleepy.mascotMood, .moodSleepy)
    }

    // MARK: photo slots

    func testPhotoSlotsAndConvenienceView() throws {
        let container = try makeInMemoryContainer()
        let context = ModelContext(container)
        let child = makeChild(in: context)
        let entry = DiaryEntry(child: child)
        context.insert(entry)

        let p1 = Data([0xA1]), p2 = Data([0xB2]), p3 = Data([0xC3])

        // set via convenience view → 依序落到三個欄位
        entry.photos = [p1, p2, p3]
        XCTAssertEqual(entry.photo1Data, p1)
        XCTAssertEqual(entry.photo2Data, p2)
        XCTAssertEqual(entry.photo3Data, p3)
        try context.save()

        let fetched = try context.fetch(FetchDescriptor<DiaryEntry>())[0]
        XCTAssertEqual(fetched.photos, [p1, p2, p3])

        // 少於 3 張：尾端欄位清空
        fetched.photos = [p3]
        XCTAssertEqual(fetched.photo1Data, p3)
        XCTAssertNil(fetched.photo2Data)
        XCTAssertNil(fetched.photo3Data)

        // 中間欄位為 nil 時 get 壓縮不留洞
        fetched.photo1Data = nil
        fetched.photo2Data = p2
        XCTAssertEqual(fetched.photos, [p2])

        // 全空
        fetched.photos = []
        XCTAssertTrue(fetched.photos.isEmpty)
        XCTAssertNil(fetched.photo1Data)
    }

    // MARK: cascade delete

    func testDeletingChildCascadesDiaryEntries() throws {
        let container = try makeInMemoryContainer()
        let context = ModelContext(container)
        let child = makeChild(in: context)

        context.insert(DiaryEntry(child: child, text: "第一篇"))
        context.insert(DiaryEntry(child: child, text: "第二篇"))
        try context.save()
        XCTAssertEqual(try context.fetch(FetchDescriptor<DiaryEntry>()).count, 2)

        context.delete(child)
        try context.save()

        // 刪小孩 → 日記連動刪光（cascade），不留孤兒。
        XCTAssertEqual(try context.fetch(FetchDescriptor<DiaryEntry>()).count, 0)
    }

    // MARK: 預設值（CloudKit 鐵則：全欄位有 default）

    func testDefaultsAreCloudKitSafe() {
        let entry = DiaryEntry(child: nil)
        XCTAssertEqual(entry.text, "")
        XCTAssertEqual(entry.mood, "")
        XCTAssertEqual(entry.audioDuration, 0)
        XCTAssertNil(entry.audioData)
        XCTAssertNil(entry.photo1Data)
        XCTAssertNil(entry.photo2Data)
        XCTAssertNil(entry.photo3Data)
        XCTAssertNil(entry.child)
    }
}
