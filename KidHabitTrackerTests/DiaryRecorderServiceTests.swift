import XCTest
import UIKit
import AVFoundation
import Speech
@testable import KidHabitTracker

/// 執行緒安全的旗標（@Sendable 閉包裡記錄「有沒有被呼叫」）。
private final class CallFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var called = false
    var value: Bool {
        lock.lock(); defer { lock.unlock() }
        return called
    }
    func mark() {
        lock.lock(); defer { lock.unlock() }
        called = true
    }
}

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

    // MARK: 5 分鐘上限（小孩停頓多，1.11 由 3 分鐘放寬）

    func testRecordingCap() {
        XCTAssertEqual(DiaryRecorderService.maxDuration, 300)
        XCTAssertFalse(DiaryRecorderService.hasReachedCap(elapsed: 0))
        XCTAssertFalse(DiaryRecorderService.hasReachedCap(elapsed: 200))
        XCTAssertFalse(DiaryRecorderService.hasReachedCap(elapsed: 299.9))
        XCTAssertTrue(DiaryRecorderService.hasReachedCap(elapsed: 300))
        XCTAssertTrue(DiaryRecorderService.hasReachedCap(elapsed: 400))
    }

    // MARK: 停頓分段的接字（連續聽寫）

    /// 停頓一次＝辨識收一段；中文段落之間要補「，」才不會糊成一串。
    func testJoinTranscriptChinese() {
        let joined = DiaryRecorderService.joinTranscript(
            segments: ["今天在學校跟小美玩溜滑梯", "後來下雨了", "我畫了一隻大恐龍"],
            language: "zh-Hant"
        )
        XCTAssertEqual(joined, "今天在學校跟小美玩溜滑梯，後來下雨了，我畫了一隻大恐龍")
    }

    /// addsPunctuation 讓段落自帶句號時，不再重複補「，」。
    func testJoinTranscriptKeepsExistingPunctuation() {
        let joined = DiaryRecorderService.joinTranscript(
            segments: ["今天好開心。", "明天還要去。"], language: "zh-Hant"
        )
        XCTAssertEqual(joined, "今天好開心。明天還要去。")
    }

    func testJoinTranscriptJapanese() {
        let joined = DiaryRecorderService.joinTranscript(
            segments: ["きょうはプールにいったよ", "とてもたのしかった"], language: "ja"
        )
        XCTAssertEqual(joined, "きょうはプールにいったよ、とてもたのしかった")
    }

    /// 英文一律以空格相接（不插中日文標點）。
    func testJoinTranscriptEnglish() {
        let joined = DiaryRecorderService.joinTranscript(
            segments: ["I played on the slide.", "Then it rained"], language: "en"
        )
        XCTAssertEqual(joined, "I played on the slide. Then it rained")
    }

    /// 尚未開口／中間空段不該產生多餘標點。
    func testJoinTranscriptSkipsEmptySegments() {
        XCTAssertEqual(
            DiaryRecorderService.joinTranscript(segments: [], language: "zh-Hant"), ""
        )
        XCTAssertEqual(
            DiaryRecorderService.joinTranscript(segments: ["", "  "], language: "zh-Hant"), ""
        )
        XCTAssertEqual(
            DiaryRecorderService.joinTranscript(
                segments: ["說完了", "", "  ", "又想到一件事"], language: "zh-Hant"
            ),
            "說完了，又想到一件事"
        )
        // 只有一段時不加任何東西
        XCTAssertEqual(
            DiaryRecorderService.joinTranscript(segments: ["只講一句"], language: "zh-Hant"),
            "只講一句"
        )
    }

    /// 未知語言（catch-all）比照中文處理。
    func testJoinTranscriptUnknownLanguageFallsBackToChinese() {
        XCTAssertEqual(
            DiaryRecorderService.joinTranscript(segments: ["前段", "後段"], language: "ko"),
            "前段，後段"
        )
    }

    // MARK: 跨停頓的字幕累積（1.11 實機 bug 的回歸測試）

    /// **實機錄影還原（2026-07-31，Austin 的 iPhone）**：on-device 辨識
    /// 在停頓後不會送 isFinal，而是把 transcript 歸零重新算，於是每句
    /// 都覆蓋前句。影片實測序列：今天 → 上 → 上直排輪課的 → 有 → 欺負。
    /// 修好後五句都必須留著。
    func testAccumulatorRealDeviceSequenceFromScreenRecording() {
        var acc = DiaryTranscriptAccumulator(language: "zh-Hant")
        // 這些回呼全部 isFinal=false、failed=false —— 正是實機的樣子
        for text in ["今", "今天"] {
            _ = acc.apply(text: text, isFinal: false, failed: false)
        }
        XCTAssertEqual(acc.transcript, "今天")

        // 停頓 → 辨識器重設，下一句從「上」開始
        _ = acc.apply(text: "上", isFinal: false, failed: false)
        XCTAssertEqual(acc.transcript, "今天，上", "前一句不可以被新句蓋掉")

        for text in ["上直排", "上直排輪課的"] {
            _ = acc.apply(text: text, isFinal: false, failed: false)
        }
        XCTAssertEqual(acc.transcript, "今天，上直排輪課的")

        _ = acc.apply(text: "有", isFinal: false, failed: false)
        _ = acc.apply(text: "欺負", isFinal: false, failed: false)
        XCTAssertEqual(acc.transcript, "今天，上直排輪課的，有，欺負")
    }

    /// 句子邊界判定：延長／修訂算同一句，分岔或大幅變短算新的一句。
    func testIsNewUtterance() {
        // 延長 → 同一句
        XCTAssertFalse(DiaryTranscriptAccumulator.isNewUtterance(previous: "今天", incoming: "今天去公園"))
        XCTAssertFalse(DiaryTranscriptAccumulator.isNewUtterance(previous: "有", incoming: "有人"))
        // 小幅修訂（同音錯字）→ 同一句
        XCTAssertFalse(DiaryTranscriptAccumulator.isNewUtterance(previous: "今天去", incoming: "今天七"))
        XCTAssertFalse(DiaryTranscriptAccumulator.isNewUtterance(previous: "我畫恐龍", incoming: "我畫恐"))
        // 完全分岔 → 新的一句
        XCTAssertTrue(DiaryTranscriptAccumulator.isNewUtterance(previous: "今天", incoming: "上"))
        XCTAssertTrue(DiaryTranscriptAccumulator.isNewUtterance(previous: "有", incoming: "欺負"))
        // 大幅變短但首字剛好相同 → 仍是新的一句（不可誤判為修訂而蓋掉舊句）
        XCTAssertTrue(DiaryTranscriptAccumulator.isNewUtterance(previous: "上直排輪課的", incoming: "上"))
        // 還沒有任何文字 → 不算新句
        XCTAssertFalse(DiaryTranscriptAccumulator.isNewUtterance(previous: "", incoming: "今天"))
    }

    /// 兩種機制並存不重複收段：偵測到新句收一次，之後 isFinal 不再收第二次。
    func testAccumulatorNoDoubleAppendWhenFinalArrivesAfterBoundary() {
        var acc = DiaryTranscriptAccumulator(language: "zh-Hant")
        _ = acc.apply(text: "第一句", isFinal: false, failed: false)
        _ = acc.apply(text: "第二句", isFinal: false, failed: false)   // 邊界：收第一句
        XCTAssertTrue(acc.apply(text: "第二句", isFinal: true, failed: false))
        XCTAssertEqual(acc.transcript, "第一句，第二句")
    }


    /// 正常情境：講一句 → 停頓收段 → 再講一句，兩句都要在。
    func testAccumulatorKeepsTextAcrossPause() {
        var acc = DiaryTranscriptAccumulator(language: "zh-Hant")
        _ = acc.apply(text: "今天", isFinal: false, failed: false)
        _ = acc.apply(text: "今天去公園", isFinal: false, failed: false)
        XCTAssertEqual(acc.transcript, "今天去公園")

        // 停頓 → 辨識判定這句結束
        XCTAssertTrue(acc.apply(text: "今天去公園。", isFinal: true, failed: false))
        XCTAssertEqual(acc.transcript, "今天去公園。")

        // 換新任務後繼續說
        _ = acc.apply(text: "然後吃冰淇淋", isFinal: false, failed: false)
        XCTAssertEqual(acc.transcript, "今天去公園。然後吃冰淇淋")
    }

    /// **Austin 實機回報**：停頓後「前一句講的話被刪除了」。
    /// 成因＝on-device 在句尾／靜默回了空的最終結果，覆蓋掉已聽到的字。
    /// 空結果永遠不得覆蓋、也不得收成空段。
    func testAccumulatorEmptyFinalNeverErasesText() {
        var acc = DiaryTranscriptAccumulator(language: "zh-Hant")
        _ = acc.apply(text: "我畫了一隻大恐龍", isFinal: false, failed: false)
        XCTAssertEqual(acc.transcript, "我畫了一隻大恐龍")

        // 空的最終結果：仍要收段，但字不能消失
        XCTAssertTrue(acc.apply(text: "", isFinal: true, failed: false))
        XCTAssertEqual(acc.transcript, "我畫了一隻大恐龍")

        // nil（純錯誤回呼）同理
        XCTAssertTrue(acc.apply(text: nil, isFinal: false, failed: true))
        XCTAssertEqual(acc.transcript, "我畫了一隻大恐龍")
    }

    /// 靜默期間辨識任務會反覆「一開就結束」——不能因此冒出空段與多餘標點。
    func testAccumulatorSilentRotationsProduceNoJunk() {
        var acc = DiaryTranscriptAccumulator(language: "zh-Hant")
        _ = acc.apply(text: "第一句", isFinal: true, failed: false)
        for _ in 0..<5 {
            XCTAssertTrue(acc.apply(text: nil, isFinal: true, failed: false))
        }
        XCTAssertEqual(acc.transcript, "第一句")
        _ = acc.apply(text: "第二句", isFinal: true, failed: false)
        XCTAssertEqual(acc.transcript, "第一句，第二句")
        XCTAssertFalse(acc.transcript.contains("，，"))
    }

    /// 靜默逾時（error 分支）也要收段，後面說的話才接得上。
    func testAccumulatorErrorAlsoClosesSegment() {
        var acc = DiaryTranscriptAccumulator(language: "zh-Hant")
        _ = acc.apply(text: "早上去游泳", isFinal: false, failed: false)
        XCTAssertTrue(acc.apply(text: nil, isFinal: false, failed: true))
        _ = acc.apply(text: "下午睡午覺", isFinal: false, failed: false)
        XCTAssertEqual(acc.transcript, "早上去游泳，下午睡午覺")
    }

    /// 多次停頓的長日記（英文以空格接字）。
    func testAccumulatorEnglishMultiplePauses() {
        var acc = DiaryTranscriptAccumulator(language: "en")
        _ = acc.apply(text: "I went to the park.", isFinal: true, failed: false)
        _ = acc.apply(text: "I saw a dog.", isFinal: true, failed: false)
        _ = acc.apply(text: "It was fun", isFinal: false, failed: false)
        XCTAssertEqual(acc.transcript, "I went to the park. I saw a dog. It was fun")
    }

    func testAccumulatorReset() {
        var acc = DiaryTranscriptAccumulator(language: "zh-Hant")
        _ = acc.apply(text: "要丟掉的內容", isFinal: true, failed: false)
        acc.reset()
        XCTAssertEqual(acc.transcript, "")
    }

    /// 換手後何時開下一個辨識任務：聽到聲音立刻開；靜默就等，
    /// 但最久 2 秒一定補開一次 —— **任何情況都不會放棄字幕**。
    func testShouldStartNextRecognition() {
        // 剛換手就聽到聲音 → 立刻開（不能讓小孩開口的第一句漏掉）
        XCTAssertTrue(
            DiaryRecorderService.shouldStartNextRecognition(level: 0.4, secondsSinceRotation: 0.05)
        )
        // 靜默中 → 先等，不空轉狂發辨識請求
        XCTAssertFalse(
            DiaryRecorderService.shouldStartNextRecognition(level: 0, secondsSinceRotation: 0.05)
        )
        XCTAssertFalse(
            DiaryRecorderService.shouldStartNextRecognition(level: 0.01, secondsSinceRotation: 1.5)
        )
        // 靜默滿 2 秒 → 還是補開一次，確保隨時聽得到
        XCTAssertTrue(
            DiaryRecorderService.shouldStartNextRecognition(level: 0, secondsSinceRotation: 2)
        )
        XCTAssertTrue(
            DiaryRecorderService.shouldStartNextRecognition(level: 0, secondsSinceRotation: 30)
        )
        // 門檻低到連小聲說話都算數
        XCTAssertLessThanOrEqual(DiaryRecorderService.speechOnsetLevel, 0.1)
    }

    // MARK: mm:ss 時鐘

    func testDiaryClockString() {
        XCTAssertEqual(TimeInterval(0).diaryClockString, "0:00")
        XCTAssertEqual(TimeInterval(7).diaryClockString, "0:07")
        XCTAssertEqual(TimeInterval(41).diaryClockString, "0:41")
        XCTAssertEqual(TimeInterval(60).diaryClockString, "1:00")
        XCTAssertEqual(TimeInterval(127).diaryClockString, "2:07")
        XCTAssertEqual(TimeInterval(180).diaryClockString, "3:00")
        XCTAssertEqual(TimeInterval(300).diaryClockString, "5:00")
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

    // MARK: 1.13 權限順序（麥克風被拒就不再要語音辨識）

    /// 模擬器重現：拒絕麥克風後立刻彈第二個「語音辨識」對話框。
    /// 修好後 mic=false 時 requestSpeech **根本不被呼叫**。
    func testRequestPermissionsSkipsSpeechWhenMicDenied() async {
        let speechAsked = CallFlag()
        let result = await DiaryRecorderService.requestPermissions(
            requestMic: { false },
            requestSpeech: { speechAsked.mark(); return true }
        )
        XCTAssertFalse(result.mic)
        XCTAssertFalse(result.speech)
        XCTAssertFalse(speechAsked.value, "麥克風被拒就不該再要語音辨識授權")
    }

    func testRequestPermissionsAsksSpeechOnlyAfterMicGranted() async {
        let speechAsked = CallFlag()
        let granted = await DiaryRecorderService.requestPermissions(
            requestMic: { true },
            requestSpeech: { speechAsked.mark(); return true }
        )
        XCTAssertTrue(speechAsked.value)
        XCTAssertTrue(granted.mic)
        XCTAssertTrue(granted.speech)

        // 語音辨識被拒不擋錄音：mic true、speech false
        let speechDenied = await DiaryRecorderService.requestPermissions(
            requestMic: { true },
            requestSpeech: { false }
        )
        XCTAssertTrue(speechDenied.mic)
        XCTAssertFalse(speechDenied.speech)
    }

    // MARK: 1.13 語音辨識授權：呼叫端要求之外還要 TCC 真的核准

    /// 「再說一次」原本寫死 speechAuthorized: true——被拒者重錄後仍開辨識
    /// 任務，0.01 秒內以 kLSRErrorDomain 300 失敗、每 2 秒換手重開。
    func testShouldUseSpeechRecognitionRequiresActualAuthorization() {
        XCTAssertTrue(DiaryRecorderService.shouldUseSpeechRecognition(
            requested: true, authorization: .authorized))
        XCTAssertFalse(DiaryRecorderService.shouldUseSpeechRecognition(
            requested: true, authorization: .denied))
        XCTAssertFalse(DiaryRecorderService.shouldUseSpeechRecognition(
            requested: true, authorization: .restricted))
        XCTAssertFalse(DiaryRecorderService.shouldUseSpeechRecognition(
            requested: true, authorization: .notDetermined))
        // 呼叫端沒要求（純錄音）→ 即使核准也不開
        XCTAssertFalse(DiaryRecorderService.shouldUseSpeechRecognition(
            requested: false, authorization: .authorized))
        // 便利屬性與系統狀態一致（測試環境通常是 notDetermined → false，不炸即可）
        XCTAssertEqual(
            DiaryRecorderService.isSpeechRecognitionAuthorized,
            SFSpeechRecognizer.authorizationStatus() == .authorized
        )
    }

    // MARK: 1.13 短 partial 首字修訂 vs 停頓後新句（時間維度）

    /// 審查重現：進→今天→今天去公園 得「進，今天去公園」；他→它們→他們去游泳
    /// 得「他，它們，他們去游泳」；我畫了→我話了一隻 得「我畫了，我話了一隻」。
    /// 這些都是同一口氣內（百毫秒級）的修訂，帶上回呼時間後要判成同一句。
    func testAccumulatorShortPartialRewriteWithinRevisionWindowIsSameUtterance() {
        let t0 = Date(timeIntervalSinceReferenceDate: 1_000)

        var park = DiaryTranscriptAccumulator(language: "zh-Hant")
        _ = park.apply(text: "進", isFinal: false, failed: false, at: t0)
        _ = park.apply(text: "今天", isFinal: false, failed: false, at: t0.addingTimeInterval(0.15))
        _ = park.apply(text: "今天去公園", isFinal: false, failed: false, at: t0.addingTimeInterval(0.4))
        XCTAssertEqual(park.transcript, "今天去公園")

        var swim = DiaryTranscriptAccumulator(language: "zh-Hant")
        _ = swim.apply(text: "他", isFinal: false, failed: false, at: t0)
        _ = swim.apply(text: "它們", isFinal: false, failed: false, at: t0.addingTimeInterval(0.12))
        _ = swim.apply(text: "他們去游泳", isFinal: false, failed: false, at: t0.addingTimeInterval(0.5))
        XCTAssertEqual(swim.transcript, "他們去游泳")

        var draw = DiaryTranscriptAccumulator(language: "zh-Hant")
        _ = draw.apply(text: "我畫了", isFinal: false, failed: false, at: t0)
        _ = draw.apply(text: "我話了一隻", isFinal: false, failed: false, at: t0.addingTimeInterval(0.2))
        XCTAssertEqual(draw.transcript, "我話了一隻")

        // 修訂完再 isFinal：只收一段、不重複
        XCTAssertTrue(draw.apply(text: "我話了一隻恐龍。", isFinal: true, failed: false, at: t0.addingTimeInterval(0.6)))
        XCTAssertEqual(draw.transcript, "我話了一隻恐龍。")
    }

    /// 同樣形狀（有→欺負）但隔了一段靜默＝停頓後的新句——舊句**絕不能**
    /// 被蓋掉（1.11 實機 bug 的鐵則），時間維度只放行「同一口氣內」的修訂。
    func testAccumulatorShortPartialAfterPauseIsStillNewUtterance() {
        let t0 = Date(timeIntervalSinceReferenceDate: 2_000)

        var acc = DiaryTranscriptAccumulator(language: "zh-Hant")
        _ = acc.apply(text: "有", isFinal: false, failed: false, at: t0)
        _ = acc.apply(text: "欺負", isFinal: false, failed: false, at: t0.addingTimeInterval(1.5))
        XCTAssertEqual(acc.transcript, "有，欺負")

        // 長句被短句取代（上直排輪課的 → 上）即使很快也算新句（辨識器重設）
        var reset = DiaryTranscriptAccumulator(language: "zh-Hant")
        _ = reset.apply(text: "上直排輪課的", isFinal: false, failed: false, at: t0)
        _ = reset.apply(text: "上", isFinal: false, failed: false, at: t0.addingTimeInterval(0.1))
        XCTAssertEqual(reset.transcript, "上直排輪課的，上")

        // 沒帶時間（舊呼叫方式）→ 行為與 1.11 完全相同：分岔一律新句
        var legacy = DiaryTranscriptAccumulator(language: "zh-Hant")
        _ = legacy.apply(text: "進", isFinal: false, failed: false)
        _ = legacy.apply(text: "今天", isFinal: false, failed: false)
        XCTAssertEqual(legacy.transcript, "進，今天")
    }

    func testIsNewUtteranceTimingDimension() {
        // 沒時間資訊：分岔一律新句（1.11 行為不變）
        XCTAssertTrue(DiaryTranscriptAccumulator.isNewUtterance(previous: "進", incoming: "今天"))
        XCTAssertTrue(DiaryTranscriptAccumulator.isNewUtterance(
            previous: "進", incoming: "今天", sinceLastUpdate: .infinity))
        // 同一口氣內 → 修訂
        XCTAssertFalse(DiaryTranscriptAccumulator.isNewUtterance(
            previous: "進", incoming: "今天", sinceLastUpdate: 0.2))
        XCTAssertFalse(DiaryTranscriptAccumulator.isNewUtterance(
            previous: "進", incoming: "今", sinceLastUpdate: 0.1))   // 等長首字換字
        // 到達視窗邊界 → 新句
        XCTAssertTrue(DiaryTranscriptAccumulator.isNewUtterance(
            previous: "進", incoming: "今天", sinceLastUpdate: DiaryTranscriptAccumulator.revisionWindow))
        // 變短的不算修訂（今天→上），即使很快
        XCTAssertTrue(DiaryTranscriptAccumulator.isNewUtterance(
            previous: "今天", incoming: "上", sinceLastUpdate: 0.1))
        // 舊句超過短假設長度就不套用（4 字分岔＝重設）
        XCTAssertTrue(DiaryTranscriptAccumulator.isNewUtterance(
            previous: "今天很開", incoming: "明天要去公園", sinceLastUpdate: 0.1))
        XCTAssertEqual(DiaryTranscriptAccumulator.shortHypothesisLength, 3)
        XCTAssertEqual(DiaryTranscriptAccumulator.revisionWindow, 0.5)
    }

    // MARK: 1.13 入庫時長以檔案實際音訊長度為準

    func testFinalDurationPrefersMeasuredAudioLength() {
        // 引擎中途自停：牆鐘 5 秒、檔案只有 1.2 秒 → 1.2
        XCTAssertEqual(DiaryRecorderService.finalDuration(measured: 1.2, elapsed: 5.0), 1.2)
        // 量不到才退回牆鐘
        XCTAssertEqual(DiaryRecorderService.finalDuration(measured: nil, elapsed: 5.0), 5.0)
        XCTAssertEqual(DiaryRecorderService.finalDuration(measured: 0, elapsed: 5.0), 5.0)
        XCTAssertEqual(DiaryRecorderService.finalDuration(measured: .nan, elapsed: 2.0), 2.0)
        XCTAssertEqual(DiaryRecorderService.finalDuration(measured: .infinity, elapsed: 2.0), 2.0)
        XCTAssertEqual(DiaryRecorderService.finalDuration(measured: nil, elapsed: -1), 0)
    }

    // MARK: 1.13 AVAudioEngineConfigurationChange

    /// 沒在錄音時收到通知是 no-op（不會憑空 finished／finalizeFailed）。
    func testEngineConfigurationChangeWhenIdleIsNoOp() async {
        let service = DiaryRecorderService()
        service.handleEngineConfigurationChange(Notification(name: .AVAudioEngineConfigurationChange))
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(service.state, .idle)
    }

    /// 真錄 integration（mic 可用時）：錄 1 秒後模擬引擎自停通知 → 應照
    /// 一般路徑收尾，且入庫時長＝檔案實際長度（與 AVAudioPlayer 一致），
    /// 不是牆鐘。mic 權限不可用或引擎起不來 → XCTSkip。
    func testEngineConfigurationChangeStopsRecordingWithMeasuredDuration() async throws {
        let permissions = await DiaryRecorderService.requestPermissions()
        try XCTSkipUnless(permissions.mic, "麥克風權限不可用——跳過真錄 integration")

        let service = DiaryRecorderService()
        do {
            try service.startRecording(speechAuthorized: false)
        } catch {
            throw XCTSkip("無可用音訊輸入裝置（\(error)）——跳過真錄 integration")
        }
        try await Task.sleep(for: .seconds(1.0))
        service.handleEngineConfigurationChange(Notification(name: .AVAudioEngineConfigurationChange))

        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            if case .finished = service.state { break }
            if case .finalizeFailed = service.state { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard case .finished(let result) = service.state else {
            XCTFail("硬體變更通知後應正常收尾，state=\(service.state)")
            return
        }
        let player = try AVAudioPlayer(data: result.audioData)
        XCTAssertEqual(result.duration, player.duration, accuracy: 0.05, "入庫時長必須等於檔案實際音訊長度")
        XCTAssertGreaterThan(result.duration, 0.3)
        XCTAssertLessThan(result.duration, 5)
        // 再收一次通知（引擎已拆）→ 狀態不變
        service.handleEngineConfigurationChange(Notification(name: .AVAudioEngineConfigurationChange))
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(service.state, .finished(result))
    }
    // MARK: - 1.14 錄音缺口

    /// 1.14：取消（「先不要記」）也要把自動鎖屏還原。
    func testCancelRestoresIdleTimer() async throws {
        let permissions = await DiaryRecorderService.requestPermissions()
        try XCTSkipUnless(permissions.mic, "麥克風權限不可用——跳過真錄 integration")
        let service = DiaryRecorderService()
        UIApplication.shared.isIdleTimerDisabled = false
        do {
            try service.startRecording(speechAuthorized: false)
        } catch {
            throw XCTSkip("無可用音訊輸入裝置（\(error)）——跳過真錄 integration")
        }
        XCTAssertTrue(UIApplication.shared.isIdleTimerDisabled, "錄音中應停用自動鎖屏")
        service.cancelRecording()
        XCTAssertFalse(UIApplication.shared.isIdleTimerDisabled, "取消後必須還原自動鎖屏")
        XCTAssertEqual(service.state, .idle)
        // 等背景 teardown（engine.stop／session 停用）真的做完再讓這支測試結束，
        // 不然下一支測試緊接著起新 engine 時，這顆還沒收尾的 session 停用可能
        // 延遲發生在它的錄音區間裡，把它的錄音錄壞（全套執行時曾經這樣間歇
        // 造成 testEngineConfigurationChangeStopsRecordingWithMeasuredDuration
        // finalizeFailed，見 DiaryRecorderService.cancelRecording 的修復註解）。
        let cancelDeadline = Date().addingTimeInterval(15)
        while service.isCancelling, Date() < cancelDeadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertFalse(service.isCancelling, "cancel 的背景 teardown 應在逾時前完成")
    }

    /// 1.14：route change——插上新裝置忽略；拔掉輸入裝置照一般路徑收尾並還原鎖屏。
    func testRouteChangeOnlyOldDeviceUnavailableStopsRecording() async throws {
        let permissions = await DiaryRecorderService.requestPermissions()
        try XCTSkipUnless(permissions.mic, "麥克風權限不可用——跳過真錄 integration")
        let service = DiaryRecorderService()
        do {
            try service.startRecording(speechAuthorized: false)
        } catch {
            throw XCTSkip("無可用音訊輸入裝置（\(error)）——跳過真錄 integration")
        }
        try await Task.sleep(for: .seconds(1.0))
        service.handleRouteChange(Self.routeChange(.newDeviceAvailable))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(service.state, .recording, "插上新裝置不該中斷錄音")

        service.handleRouteChange(Self.routeChange(.oldDeviceUnavailable))
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            if case .finished = service.state { break }
            if case .finalizeFailed = service.state { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard case .finished(let result) = service.state else {
            XCTFail("拔掉輸入裝置後應正常收尾，state=\(service.state)")
            return
        }
        XCTAssertGreaterThan(result.duration, 0.3)
        XCTAssertFalse(UIApplication.shared.isIdleTimerDisabled, "收尾後必須還原自動鎖屏")
    }

    /// 沒在錄音時 route change／media services reset 都是 no-op。
    func testRouteChangeAndMediaResetWhenIdleAreNoOps() async {
        let service = DiaryRecorderService()
        service.handleRouteChange(Self.routeChange(.oldDeviceUnavailable))
        service.handleMediaServicesReset(Notification(name: AVAudioSession.mediaServicesWereResetNotification))
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(service.state, .idle)
    }

    private static func routeChange(_ reason: AVAudioSession.RouteChangeReason) -> Notification {
        Notification(
            name: AVAudioSession.routeChangeNotification, object: nil,
            userInfo: [AVAudioSessionRouteChangeReasonKey: reason.rawValue]
        )
    }
}
