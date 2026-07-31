import XCTest
@testable import KidHabitTracker

/// Unit tests for the 1.11 diary recorder's pure logic: the app-language →
/// SFSpeechRecognizer locale mapping, the audio-level normalization used by
/// the waveform, the 3-minute cap, the mm:ss clock formatting, and the
/// engine-free parts of the state machine (idle → cancel is a no-op that
/// stays idle; stop without a recording never yields a phantom result).
/// The real AVAudioEngine/microphone path is exercised by the simulator
/// smoke test, not here.
@MainActor
final class DiaryRecorderServiceTests: XCTestCase {

    // MARK: locale 映射（zh-TW→zh_TW / en→en_US / ja→ja_JP）

    func testRecognizerLocaleMapping() {
        XCTAssertEqual(DiaryRecorderService.recognizerLocaleIdentifier(forAppLanguage: "zh-Hant"), "zh_TW")
        XCTAssertEqual(DiaryRecorderService.recognizerLocaleIdentifier(forAppLanguage: "zh-Hant-TW"), "zh_TW")
        XCTAssertEqual(DiaryRecorderService.recognizerLocaleIdentifier(forAppLanguage: "zh"), "zh_TW")
        XCTAssertEqual(DiaryRecorderService.recognizerLocaleIdentifier(forAppLanguage: "en"), "en_US")
        XCTAssertEqual(DiaryRecorderService.recognizerLocaleIdentifier(forAppLanguage: "en-GB"), "en_US")
        XCTAssertEqual(DiaryRecorderService.recognizerLocaleIdentifier(forAppLanguage: "ja"), "ja_JP")
        XCTAssertEqual(DiaryRecorderService.recognizerLocaleIdentifier(forAppLanguage: "ja-JP"), "ja_JP")
        // 未知語言 → 回 app 的 source language（zh_TW），不會炸
        XCTAssertEqual(DiaryRecorderService.recognizerLocaleIdentifier(forAppLanguage: "fr"), "zh_TW")
        XCTAssertEqual(DiaryRecorderService.recognizerLocaleIdentifier(forAppLanguage: ""), "zh_TW")
    }

    // MARK: 音量正規化（averagePower dB → 0…1）

    func testNormalizedLevel() {
        // 靜音底線以下 → 0
        XCTAssertEqual(DiaryRecorderService.normalizedLevel(fromPower: -160), 0)
        XCTAssertEqual(DiaryRecorderService.normalizedLevel(fromPower: -50), 0)
        // 滿格
        XCTAssertEqual(DiaryRecorderService.normalizedLevel(fromPower: 0), 1, accuracy: 0.001)
        // 中間值單調遞增
        let quiet = DiaryRecorderService.normalizedLevel(fromPower: -40)
        let loud = DiaryRecorderService.normalizedLevel(fromPower: -10)
        XCTAssertGreaterThan(loud, quiet)
        XCTAssertEqual(quiet, 0.2, accuracy: 0.001)   // (-40+50)/50
        XCTAssertEqual(loud, 0.8, accuracy: 0.001)    // (-10+50)/50
        // 非法輸入不炸
        XCTAssertEqual(DiaryRecorderService.normalizedLevel(fromPower: .nan), 0)
        XCTAssertEqual(DiaryRecorderService.normalizedLevel(fromPower: .infinity), 0)
    }

    // MARK: 3 分鐘上限

    func testRecordingCap() {
        XCTAssertEqual(DiaryRecorderService.maxDuration, 180)
        XCTAssertFalse(DiaryRecorderService.hasReachedCap(elapsed: 0))
        XCTAssertFalse(DiaryRecorderService.hasReachedCap(elapsed: 179.9))
        XCTAssertTrue(DiaryRecorderService.hasReachedCap(elapsed: 180))
        XCTAssertTrue(DiaryRecorderService.hasReachedCap(elapsed: 200))
    }

    // MARK: mm:ss 時鐘

    func testDiaryClockString() {
        XCTAssertEqual(TimeInterval(0).diaryClockString, "0:00")
        XCTAssertEqual(TimeInterval(7).diaryClockString, "0:07")
        XCTAssertEqual(TimeInterval(41).diaryClockString, "0:41")
        XCTAssertEqual(TimeInterval(60).diaryClockString, "1:00")
        XCTAssertEqual(TimeInterval(127).diaryClockString, "2:07")
        XCTAssertEqual(TimeInterval(180).diaryClockString, "3:00")
    }

    // MARK: state machine（不碰引擎的轉換）

    func testInitialStateIsIdle() {
        let service = DiaryRecorderService()
        XCTAssertEqual(service.state, .idle)
        XCTAssertEqual(service.elapsed, 0)
        XCTAssertEqual(service.level, 0)
        XCTAssertEqual(service.partialText, "")
        XCTAssertFalse(service.speechActive)
    }

    func testStopWithoutRecordingStaysIdle() {
        // 沒在錄音時 stop 是 no-op：不會憑空生出 finished 結果。
        let service = DiaryRecorderService()
        service.stopRecording()
        XCTAssertEqual(service.state, .idle)
    }

    func testCancelFromIdleIsSafeAndResets() {
        let service = DiaryRecorderService()
        service.cancelRecording()
        XCTAssertEqual(service.state, .idle)
        XCTAssertEqual(service.elapsed, 0)
        XCTAssertEqual(service.partialText, "")
    }

    func testRecorderStateEquatable() {
        // finished 帶 result payload 的相等性（onChange(of: state) 依賴它）。
        let a = DiaryRecordingResult(audioData: Data([1]), duration: 3, text: "hi")
        let b = DiaryRecordingResult(audioData: Data([1]), duration: 3, text: "hi")
        let c = DiaryRecordingResult(audioData: Data([2]), duration: 3, text: "hi")
        XCTAssertEqual(DiaryRecorderState.finished(a), DiaryRecorderState.finished(b))
        XCTAssertNotEqual(DiaryRecorderState.finished(a), DiaryRecorderState.finished(c))
        XCTAssertNotEqual(DiaryRecorderState.idle, DiaryRecorderState.recording)
    }
}
