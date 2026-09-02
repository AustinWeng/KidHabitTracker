import Foundation
import AVFoundation

// MARK: - 1.11 修復批：錄音 m4a 入庫前驗證

/// 通過三道閘門的音檔＋CoreAudio 量到的實際時長（秒）。
struct DiaryValidatedAudio: Sendable, Equatable {
    let data: Data
    let duration: TimeInterval
}

/// 錄音檔入庫前的資料完整性驗證（1.11 blocker 修復）。
///
/// 背景：AVAudioFile 直寫 AAC 的 .m4a 要等「最後一個 strong reference
/// 釋放（dealloc）」才寫出 moov header；1.10 的 stopRecording 在 header
/// 落盤前就把檔案讀進 DB 並刪掉原檔——入庫的是 `ftyp`＋size=0 全零佔位
/// ＋裸 mdat 資料的壞檔（AVAudioPlayer init 直接
/// kAudioFileUnsupportedDataFormatError），且原檔已刪＝原聲永久遺失。
///
/// 三道閘門，全過才准入庫、才准刪暫存檔（DiaryRecorderService.stopRecording）：
/// 1. `containsMoovBox`：MP4 頂層 box 掃描——moov 沒落盤＝finalize 未完成；
/// 2. `AVAudioPlayer(data:)` init 成功——CoreAudio 真的認得這份資料；
/// 3. `duration > 0`——不是零長度空殼。
enum DiaryAudioValidator {

    // MARK: 三道閘門

    /// MP4/M4A 頂層 box 走訪找 `moov`（ISO/IEC 14496-12）。
    /// box = 4 bytes big-endian size＋4 bytes type；size==1 → 接 8 bytes
    /// 64-bit largesize；size==0 → box 延伸到 EOF（只允許最後一個 box——
    /// 掃到這裡還沒見到 moov 就不會再有了）。
    ///
    /// AVAudioFile 產物的實際佈局（host 端實測）：finalize 時 moov
    /// **回填在 ftyp 之後的預留區**（ftyp→moov→free→mdat）；1.10 損壞
    /// 樣本正是回填前的樣子——ftyp 之後接 size=0 的全零佔位。
    /// moov 除了 type 出現，box 本體也要完整（尺寸聲明不得超出實際
    /// 資料）才算數——截斷的 moov 一樣是壞檔。
    static func containsMoovBox(in data: Data) -> Bool {
        let moovType = Array("moov".utf8)
        var offset = 0
        while offset + 8 <= data.count {
            let size32 = bigEndianUInt32(data, at: offset)
            let typeStart = data.startIndex + offset + 4
            let isMoov = data[typeStart..<typeStart + 4].elementsEqual(moovType)

            let boxSize: UInt64
            if size32 == 0 {
                // 最後一個 box 延伸到檔尾：是 moov 就算存在（內容驗證
                // 交給 AVAudioPlayer 閘門），否則 moov 已無處可容身。
                return isMoov
            } else if size32 == 1 {
                guard offset + 16 <= data.count else { return false }
                boxSize = bigEndianUInt64(data, at: offset + 8)
                guard boxSize >= 16 else { return false }
            } else {
                boxSize = UInt64(size32)
                guard boxSize >= 8 else { return false }
            }
            // 尺寸聲明超出實際資料＝截斷檔（含截斷的 moov），視同無效。
            guard boxSize <= UInt64(data.count - offset) else { return false }
            if isMoov { return true }
            offset += Int(boxSize)
        }
        return false
    }

    /// 完整驗證：moov 存在＋AVAudioPlayer 能 init＋時長 > 0。
    static func validate(_ data: Data) -> Bool {
        validatedAudio(data) != nil
    }

    /// 三道閘門全過 → 回傳資料＋CoreAudio 量到的**實際音訊時長**（1.13：
    /// 入庫時長改以此為準，不再信牆鐘 elapsed）；任一閘門不過回 nil。
    static func validatedAudio(_ data: Data) -> DiaryValidatedAudio? {
        guard !data.isEmpty, containsMoovBox(in: data) else { return nil }
        guard let player = try? AVAudioPlayer(data: data), player.duration > 0 else {
            return nil
        }
        return DiaryValidatedAudio(data: data, duration: player.duration)
    }

    // MARK: 輪詢重讀（stopRecording 的收尾閘門）

    /// 反覆「重讀檔案→驗證」直到通過或超時。釋放順序正確時第一輪就會
    /// 過；輪詢是對檔案系統／編碼器尾端延遲的保險。**只讀不刪**——
    /// 驗不過時原檔的去留由呼叫端決定（規則：驗不過絕不刪）。
    /// - Returns: 通過驗證的完整檔案內容；超時仍驗不過回 nil。
    static func awaitValidatedAudio(
        at url: URL,
        timeout: TimeInterval = 3.0,
        pollInterval: TimeInterval = 0.1
    ) async -> Data? {
        await awaitValidatedRecording(at: url, timeout: timeout, pollInterval: pollInterval)?.data
    }

    /// 同 `awaitValidatedAudio`，但連實際時長一起回（stopRecording 用）。
    static func awaitValidatedRecording(
        at url: URL,
        timeout: TimeInterval = 3.0,
        pollInterval: TimeInterval = 0.1
    ) async -> DiaryValidatedAudio? {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            if let data = try? Data(contentsOf: url), let validated = validatedAudio(data) {
                return validated
            }
            guard Date() < deadline else { return nil }
            try? await Task.sleep(for: .seconds(pollInterval))
        }
    }

    // MARK: byte helpers（Data slice 安全：一律經 startIndex 折算）

    private static func bigEndianUInt32(_ data: Data, at offset: Int) -> UInt32 {
        let i = data.startIndex + offset
        return UInt32(data[i]) << 24 | UInt32(data[i + 1]) << 16
            | UInt32(data[i + 2]) << 8 | UInt32(data[i + 3])
    }

    private static func bigEndianUInt64(_ data: Data, at offset: Int) -> UInt64 {
        let i = data.startIndex + offset
        var value: UInt64 = 0
        for b in 0..<8 { value = value << 8 | UInt64(data[i + b]) }
        return value
    }
}
