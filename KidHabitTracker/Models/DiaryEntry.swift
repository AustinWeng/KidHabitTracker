import Foundation
import SwiftData

/// 1.11 語音日記：小孩對星寶說的一篇日記（原聲＋辨識文字＋照片＋心情）。
///
/// 同步範圍（鐵則）：本機＋同 Apple ID 私有庫鏡射（SwiftData CloudKit 自動），
/// **絕不進家庭公有快照** —— SnapshotSchema v4 不加欄位、SnapshotMergeService
/// 不認識這個 model，1.10 以前版本零影響。
///
/// CloudKit 鐵則：全欄位 optional 或帶 default、關係 optional。
/// 音檔／照片用 `.externalStorage`（CloudKit 鏡射時自動轉 CKAsset），
/// 照片拆三個獨立欄位而非 `[Data]` —— transformable 陣列的 CloudKit
/// 相容性不如純 Data 欄位穩（同頭像 photoData pattern）。
@Model
final class DiaryEntry {
    var id: UUID = UUID()
    var child: UserProfile?
    /// 日記所屬日（＝createdAt 當天；清單分組顯示用）。
    var date: Date = Date()
    /// 辨識出的（或小孩自己改過的）日記文字；純錄音日記可為空。
    var text: String = ""
    /// 心情原始字串："happy"/"okay"/"sad"/"angry"/"sleepy"，"" = 沒選。
    /// 存 raw string（不存 enum）—— 未來新值不會弄壞舊列的 decode。
    var mood: String = ""
    /// 原聲時長（秒）。
    var audioDuration: Double = 0
    /// 原聲 m4a（AAC）。externalStorage → 檔案系統存放、CloudKit 轉 asset。
    @Attribute(.externalStorage) var audioData: Data? = nil
    /// 拍立得照片（JPEG，最多 3 張）。三個獨立欄位比 [Data] 的
    /// CloudKit 相容性穩 —— 同 UserProfile.avatarImageData pattern。
    @Attribute(.externalStorage) var photo1Data: Data? = nil
    @Attribute(.externalStorage) var photo2Data: Data? = nil
    @Attribute(.externalStorage) var photo3Data: Data? = nil
    var createdAt: Date = Date()
    var updatedAt: Date = Date()

    /// Typed view over the raw `mood` string（同 PenaltyRecord.statusEnum
    /// 慣例）；nil = 沒選心情。
    @Transient
    var moodKind: DiaryMood? {
        get { DiaryMood(rawValue: mood) }
        set { mood = newValue?.rawValue ?? "" }
    }

    /// 三個照片欄位的便利視圖（保序、壓縮 nil）。set 依序填回三欄位。
    @Transient
    var photos: [Data] {
        get { [photo1Data, photo2Data, photo3Data].compactMap { $0 } }
        set {
            photo1Data = newValue.count > 0 ? newValue[0] : nil
            photo2Data = newValue.count > 1 ? newValue[1] : nil
            photo3Data = newValue.count > 2 ? newValue[2] : nil
        }
    }

    init(
        child: UserProfile?,
        text: String = "",
        mood: DiaryMood? = nil,
        audioData: Data? = nil,
        audioDuration: Double = 0
    ) {
        self.id = UUID()
        self.child = child
        self.date = Date()
        self.text = text
        self.mood = mood?.rawValue ?? ""
        self.audioData = audioData
        self.audioDuration = audioDuration
        self.createdAt = Date()
        self.updatedAt = Date()
    }
}

/// 日記心情（星寶臉譜 5 選 1）。raw value 即 `DiaryEntry.mood` 存的字串。
enum DiaryMood: String, Codable, CaseIterable {
    case happy
    case okay
    case sad
    case angry
    case sleepy

    /// 對應的星寶臉譜（心情選擇器與清單角標共用）。
    var mascotMood: MascotMood {
        switch self {
        case .happy:  return .moodHappy
        case .okay:   return .moodOkay
        case .sad:    return .moodSad
        case .angry:  return .moodAngry
        case .sleepy: return .moodSleepy
        }
    }

    var displayName: String {
        switch self {
        case .happy:  return String(localized: "開心")
        case .okay:   return String(localized: "還好")
        case .sad:    return String(localized: "想哭")
        case .angry:  return String(localized: "生氣")
        case .sleepy: return String(localized: "想睡")
        }
    }
}
