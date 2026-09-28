import Foundation
import AVFoundation
import Speech
import Observation
import UIKit

// MARK: - 1.11 語音日記錄音＋即時辨識

/// 錄音狀態機：idle →（startRecording）→ recording →（stop / 5 分鐘自動停）
/// → finished(result) 或 finalizeFailed；「先不要記」= cancel → idle 並丟棄檔案。
enum DiaryRecorderState: Equatable {
    case idle
    case recording
    case finished(DiaryRecordingResult)
    /// 1.11 修復批：停止後音檔驗證（moov＋可解碼＋時長>0）超時仍不過
    /// ——**沒有入庫**、暫存檔保留在 tmp 供診斷；UI 顯示星寶重錄提示。
    case finalizeFailed
}

/// 一次錄音的完整產出：m4a 音檔＋實際時長＋辨識文字（不可辨識時為空）。
struct DiaryRecordingResult: Equatable {
    let audioData: Data
    let duration: TimeInterval
    let text: String
}

/// tap block 與 teardown 之間共享的 AVAudioFile 持有盒（1.11 修復批）。
///
/// 1.10 bug 根因：tap closure 直接 strong capture AVAudioFile——
/// `removeTap` 之後 AVAudioEngine 內部何時釋放 closure **沒有保證**
/// （實測 moov 遲遲不落盤），AVAudioFile 因此不 dealloc、moov header
/// 不寫出，stopRecording 讀到的永遠是 `ftyp`＋全零佔位的壞檔。
/// 修法：tap 只 capture 這顆盒子，不 capture 檔案本體。teardown
/// （removeTap→engine.stop 之後，render 回呼已不可能再來）把 `file`
/// 置 nil——此刻盒子是唯一持有者，AVAudioFile 立即 dealloc 並同步
/// 寫出 moov，之後的「重讀→驗證」才有東西可驗。
final class DiaryTapWriterBox: @unchecked Sendable {
    /// render thread 讀（write(from:)）、teardown thread 置 nil；
    /// 兩者由「removeTap→engine.stop 之後才置 nil」的順序隔開，
    /// 無並行視窗。
    var file: AVAudioFile?
    init(file: AVAudioFile) { self.file = file }
}

/// tap block 與 main actor 之間共享的辨識 request 持有盒。
///
/// 為什麼要盒子：SFSpeechRecognizer 聽到一段靜默就判定「這句說完了」，
/// 送出 isFinal 後**任務直接結束**——之後往同一個 request 餵 buffer 全部
/// 石沉大海。小孩邊想邊說、停頓頻繁，這是必然會踩到的路徑，症狀是
/// 字幕停在停頓前那句、後面說什麼都不再出現（錄音本身不受影響）。
/// 修法是停頓後換一個新的 request 接著聽；tap 只 capture 這顆盒子，
/// 才能在不重裝 tap（會漏音）的前提下換掉 request。
final class DiaryRecognitionBox: @unchecked Sendable {
    /// render thread 讀（append）、main actor 換手；換手時 append 到舊
    /// request 只是 no-op，不會壞資料，故無需鎖。
    var request: SFSpeechAudioBufferRecognitionRequest?
    init(request: SFSpeechAudioBufferRecognitionRequest?) { self.request = request }
}

/// 跨「停頓」的字幕累積器（純邏輯，單元測試直測）。
///
/// **這裡是 1.11 字幕 bug 的真正戰場，機制由實機錄影確認：**
/// on-device 辨識在小孩講完一句、停頓之後，**任務不會結束**（沒有
/// isFinal、沒有 error），而是把自己的 transcript 歸零、從下一句重新
/// 開始算。所以回呼送來的 `bestTranscription` 只涵蓋「當前這一句」。
/// 若照單全收地覆蓋顯示，使用者看到的就是「前面講的話被刪掉了」
/// （實測序列：今天 → 上 → 上直排輪課的 → 有 → 欺負，每句都覆蓋前句）。
///
/// 因此累積規則是**比對前後文字自己判斷句子邊界**，不能只等 isFinal：
/// 1. 新文字延長舊文字／只是小幅修訂 → 同一句，覆蓋當前段落。
/// 2. 新文字與舊文字從很前面就分岔（含大幅變短）→ 辨識器重設了，
///    把舊的收起來成為獨立一句，再開始記新的。
/// 3. 空結果永遠不覆蓋已經聽到的字，也不收成空段。
struct DiaryTranscriptAccumulator {
    /// 已收段的句子（每次停頓收一段）。
    private(set) var finalized: [String] = []
    /// 當前這段辨識中的文字。
    private(set) var current: String = ""
    let language: String
    /// 上一次收到非空 partial 的時間（1.13 時間維度；nil = 沒有時間資訊）。
    private var lastUpdateAt: Date?

    init(language: String) { self.language = language }

    /// 「短假設」上限（字元數）：partial 不超過這麼多字時，辨識器仍可能
    /// 把它整個改寫（首字同音誤判：進→今天、他→它們）。
    static let shortHypothesisLength = 3

    /// 「同一口氣的修訂」時間視窗（秒）。辨識器修訂 partial 的節奏是
    /// 百毫秒級；停頓後才會出現的新句至少隔了端點靜默（≥ 0.5 秒）。
    static let revisionWindow: TimeInterval = 0.5

    /// 顯示用的完整字幕。
    var transcript: String {
        DiaryRecorderService.joinTranscript(segments: finalized + [current], language: language)
    }

    /// 新來的文字是否屬於「新的一句」（辨識器把 transcript 歸零了）。
    ///
    /// 判準：延長算同一句；否則看共同前綴佔舊句多少——修訂（「今天去」→
    /// 「今天七」）共同前綴仍高，重設（「今天」→「上」、「上直排輪課的」
    /// →「上」）則從很前面就分岔或大幅變短。
    ///
    /// 1.13 補上時間維度 `sinceLastUpdate`（距上一個非空 partial 的秒數）：
    /// 純比字串分不出「進→今天」（首字修訂）和「有→欺負」（停頓後新句）
    /// ——兩者形狀一模一樣。差別在**時間**：修訂在同一口氣內百毫秒級
    /// 接連到來，新句則隔著一段靜默。所以只有「舊句是短假設（≤3 字）、
    /// 新字串不比舊句短、而且是 0.5 秒內接著來的」才視為修訂；沒有時間
    /// 資訊（`.infinity`）一律照舊判新句——寧可多一個殘字，也絕不把
    /// 停頓前的句子蓋掉（1.11 實機 bug 的鐵則）。
    static func isNewUtterance(
        previous: String, incoming: String, sinceLastUpdate: TimeInterval = .infinity
    ) -> Bool {
        guard !previous.isEmpty else { return false }
        if incoming.hasPrefix(previous) { return false }   // 延長＝同一句
        let common = previous.commonPrefix(with: incoming).count
        if Double(common) / Double(previous.count) >= 0.6 { return false }   // 小幅修訂
        if previous.count <= shortHypothesisLength,
           incoming.count >= previous.count,
           sinceLastUpdate < revisionWindow {
            return false   // 短假設在同一口氣內被整個改寫＝首字修訂，不是新句
        }
        return true
    }

    /// 套用一次辨識回呼；回傳 true 代表辨識任務已結束、該換新任務。
    ///
    /// 注意：句子邊界**不是**靠 isFinal 判斷（實機上停頓時它根本不會來），
    /// 而是靠 isNewUtterance 比對前後文字，見型別註解。
    /// `at`：這次回呼的時間（1.13）；nil = 不用時間維度，分岔一律當新句。
    mutating func apply(text: String?, isFinal: Bool, failed: Bool, at now: Date? = nil) -> Bool {
        if let text {
            let incoming = text.trimmingCharacters(in: .whitespacesAndNewlines)
            // 空結果不覆蓋已聽到的字（on-device 句尾偶爾回空）。
            if !incoming.isEmpty {
                let since: TimeInterval
                if let now, let lastUpdateAt {
                    since = now.timeIntervalSince(lastUpdateAt)
                } else {
                    since = .infinity
                }
                if Self.isNewUtterance(previous: current, incoming: incoming, sinceLastUpdate: since) {
                    finalized.append(current)   // 舊句收好，別被新句蓋掉
                }
                current = incoming
                lastUpdateAt = now
            }
        }
        guard isFinal || failed else { return false }
        let segment = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !segment.isEmpty { finalized.append(segment) }
        current = ""
        lastUpdateAt = nil
        return true
    }

    mutating func reset() {
        finalized = []
        current = ""
        lastUpdateAt = nil
    }
}

/// AVAudioEngine 錄音（AAC .m4a 直寫）＋ SFSpeechRecognizer on-device
/// 即時字幕。設計要點：
/// * 單一 inputNode tap 同時餵 (a) AVAudioFile —— `AVAudioFile(forWriting:
///   settings:)` 用 AAC settings 建檔後，write(from:) 會自動把 tap 的 PCM
///   buffer 編成 AAC（最簡可靠路線，不繞 AVAudioConverter）；
///   (b) SFSpeechAudioBufferRecognitionRequest 的 partial results。
/// * on-device only：`requiresOnDeviceRecognition = true`，語音不出裝置。
///   裝置／語言不支援 on-device 就完全不辨識 —— **錄音照常**，UI 顯示
///   「錄好也聽得到喔」。
/// * 上限 5 分鐘自動停；audio level（RMS→dB 正規化）供波形動畫。
/// * 停頓不中斷：辨識任務被靜默結束後自動換手接著聽（見 DiaryRecognitionBox）。
@MainActor
@Observable
final class DiaryRecorderService {

    // MARK: 對外狀態

    private(set) var state: DiaryRecorderState = .idle
    /// 錄音經過秒數（UI 計時）。
    private(set) var elapsed: TimeInterval = 0
    /// 0…1 正規化音量（波形動畫）。
    private(set) var level: Float = 0
    /// 即時字幕：已收段的句子＋當前這段的 partial，接成一整段。
    private(set) var partialText: String = ""
    /// 本次錄音是否有 on-device 辨識在跑（false → UI 顯示「錄好也聽得到喔」）。
    private(set) var speechActive: Bool = false

    /// 錄音上限（秒）。小孩邊想邊說停頓多，5 分鐘留足餘裕。
    static let maxDuration: TimeInterval = 300

    // MARK: 內部

    private var engine: AVAudioEngine?
    /// 下混 mono 的 mixer（tap 掛在它身上，teardown 時要 removeTap）。
    private var tapNode: AVAudioMixerNode?
    /// AVAudioFile 的唯一持有路徑（tap block 也只透過它寫檔）——
    /// teardown 置 nil 才能觸發 dealloc/flush moov，見 DiaryTapWriterBox。
    private var writerBox: DiaryTapWriterBox?
    private var recognizer: SFSpeechRecognizer?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    /// tap 餵音訊的目標（換 request 時只換盒內容，不重裝 tap）。
    private var recognitionBox: DiaryRecognitionBox?
    /// 跨換手的字幕累積（收段規則見 DiaryTranscriptAccumulator）。
    private var transcript = DiaryTranscriptAccumulator(language: "zh-Hant")
    /// 任務世代：換手後舊任務仍可能吐 callback，用它擋掉。
    private var recognitionGeneration: Int = 0
    /// 上次換手時間；與 pendingRestart 一起決定何時開下一個辨識任務。
    private var lastRotationAt: Date?
    /// 已收段、等著開下一個辨識任務（等說話或等逾時，見 tick）。
    private var pendingRecognitionRestart = false
    private var timer: Timer?
    private var startDate: Date?
    private var fileURL: URL?
    /// tap thread 寫入、main thread 讀取的音量暫存。@ObservationIgnored：這是
    /// 內部暫存不是 UI 狀態（UI 讀的是 level），留在 @Observable 追蹤裡會讓
    /// nonisolated(unsafe) 失效（Swift 6.4 警告）。
    @ObservationIgnored private nonisolated(unsafe) var latestPower: Float = 0

    // MARK: 權限

    /// 麥克風＋語音辨識權限（**首次點錄音鈕**才呼叫，冷啟動不彈）。
    /// 回傳：mic 是否可錄音、speech 是否可辨識。speech 拒絕不擋錄音。
    /// nonisolated：TCC 的授權 callback 在背景 queue 回呼——若 closure
    /// 繼承本 class 的 @MainActor isolation，Swift 6 runtime 的
    /// dispatch_assert_queue 會直接 SIGTRAP（實測）。
    nonisolated static func requestPermissions() async -> (mic: Bool, speech: Bool) {
        await requestPermissions(
            requestMic: { await AVAudioApplication.requestRecordPermission() },
            requestSpeech: {
                await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                    SFSpeechRecognizer.requestAuthorization { status in
                        continuation.resume(returning: status == .authorized)
                    }
                }
            }
        )
    }

    /// 可注入版（單元測試直測）。1.13：麥克風被拒就**到此為止**——不再緊接
    /// 著彈第二個「語音辨識」系統對話框（沒有麥克風的辨識毫無意義，兩個
    /// 對話框連發只讓家長觀感更差）。
    nonisolated static func requestPermissions(
        requestMic: @Sendable () async -> Bool,
        requestSpeech: @Sendable () async -> Bool
    ) async -> (mic: Bool, speech: Bool) {
        guard await requestMic() else { return (mic: false, speech: false) }
        return (mic: true, speech: await requestSpeech())
    }

    /// 語音辨識目前是否已核准（同步查 TCC，不彈窗）。「再說一次」重錄時
    /// 用這個，**不再寫死 true**（1.13 修復：被拒者重錄後字幕卡誤顯
    /// 「星寶在聽…」、辨識任務每 2 秒失敗重開一次）。
    nonisolated static var isSpeechRecognitionAuthorized: Bool {
        SFSpeechRecognizer.authorizationStatus() == .authorized
    }

    /// 是否該啟動 on-device 辨識：呼叫端要求 **且** TCC 實際核准——
    /// 呼叫端說 true 但授權其實是 denied/notDetermined 時不啟動，
    /// 否則 recognitionTask 會在 0.01 秒內以 kLSRErrorDomain 300 失敗、
    /// 進入換手重開的空轉迴圈。
    nonisolated static func shouldUseSpeechRecognition(
        requested: Bool, authorization: SFSpeechRecognizerAuthorizationStatus
    ) -> Bool {
        requested && authorization == .authorized
    }

    // MARK: 純函數（單元測試直測）

    /// app 語言 → SFSpeechRecognizer locale 映射。
    /// zh-Hant* → zh_TW（繁中台灣）、en* → en_US、ja* → ja_JP；
    /// 未知語言回 zh_TW（app 的 source language）。
    static func recognizerLocaleIdentifier(forAppLanguage language: String) -> String {
        if language.hasPrefix("zh") { return "zh_TW" }
        if language.hasPrefix("en") { return "en_US" }
        if language.hasPrefix("ja") { return "ja_JP" }
        return "zh_TW"
    }

    /// averagePower(dB, −160…0) → 0…1 正規化（波形動畫）。
    /// −50 dB 以下視為靜音，0 dB = 滿格。
    static func normalizedLevel(fromPower power: Float) -> Float {
        let floor: Float = -50
        guard power.isFinite, power > floor else { return 0 }
        return min(max((power - floor) / -floor, 0), 1)
    }

    /// 是否已達 5 分鐘上限（自動停判定）。
    static func hasReachedCap(elapsed: TimeInterval) -> Bool {
        elapsed >= maxDuration
    }

    /// 句末標點集合（中英日通用）——已經以標點收尾的段落不再補接續符號。
    nonisolated private static let sentenceTerminators: Set<Character> = [
        "。", "．", "！", "？", "、", "，", "…", ".", "!", "?", ",",
    ]

    /// 視為「開始說話」的音量門檻（normalizedLevel）。
    static let speechOnsetLevel: Float = 0.05

    /// 靜默時最久多久補開一次辨識任務（秒）——避免完全不聽。
    static let maxRecognitionRestartWait: TimeInterval = 2

    /// 換手後何時開下一個辨識任務。
    ///
    /// 靜默中的辨識任務會「一開就結束」（沒東西可聽），若無條件立刻重開
    /// 就會空轉狂發請求（iOS 對辨識請求有頻率上限，打到就整個不能辨識）。
    /// 但**絕不能因此放棄字幕**——那會讓小孩停頓一下就再也沒有字。
    /// 折衷：靜默就等，一聽到聲音立刻開；最久 2 秒也會補開一次。
    static func shouldStartNextRecognition(
        level: Float, secondsSinceRotation: TimeInterval
    ) -> Bool {
        level >= speechOnsetLevel || secondsSinceRotation >= maxRecognitionRestartWait
    }

    /// 把「停頓分段」的句子接回一整段日記文字。
    ///
    /// 每次停頓都會讓辨識收一段，直接首尾相連在中日文會變成沒有斷句的
    /// 長串（「今天在學校玩後來下雨了」）。故：英文以空格相接；中日文
    /// 補上「，」／「、」，但若前段已自帶標點就不重複補。
    nonisolated static func joinTranscript(segments: [String], language: String) -> String {
        let parts = segments
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard var joined = parts.first else { return "" }
        let isLatin = language.hasPrefix("en")
        for part in parts.dropFirst() {
            let endsWithPunctuation = joined.last.map { sentenceTerminators.contains($0) } ?? false
            if isLatin {
                joined += " "
            } else if !endsWithPunctuation {
                joined += language.hasPrefix("ja") ? "、" : "，"
            }
            joined += part
        }
        return joined
    }

    // MARK: 錄音生命週期

    enum RecorderError: LocalizedError {
        case engineSetupFailed
        var errorDescription: String? { String(localized: "錄音器啟動失敗，請再試一次。") }
    }

    /// 開始錄音（呼叫端已確認 mic 權限）。`speechAuthorized` = 語音辨識
    /// 權限是否核准 —— 沒核准就純錄音。
    func startRecording(speechAuthorized: Bool) throws {
        guard case .idle = state else { return }

        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
        try session.setActive(true, options: .notifyOthersOnDeactivation)

        let engine = AVAudioEngine()
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        // 模擬器沒有輸入裝置時 format 會是 0Hz/0ch —— 明確失敗。
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw RecorderError.engineSetupFailed
        }
        // 統一過一顆 mixer 下混成單聲道再 tap：模擬器的 host mic 是
        // 3ch aggregate（mono+L+R），AAC encoder 直接吃 3ch 會
        // AudioCodecInitialize failed（error 560226676，實測）；真機的
        // 立體聲外接麥克風同理。mixer 出口接 mainMixer 但音量 0 ——
        // render graph 需要拉到 output tap 才會觸發，不能外放（回授）。
        let mixer = AVAudioMixerNode()
        engine.attach(mixer)
        engine.connect(input, to: mixer, format: inputFormat)
        guard let monoFormat = AVAudioFormat(
            standardFormatWithSampleRate: inputFormat.sampleRate, channels: 1
        ) else {
            throw RecorderError.engineSetupFailed
        }
        engine.connect(mixer, to: engine.mainMixerNode, format: monoFormat)
        engine.mainMixerNode.outputVolume = 0

        // AAC .m4a 直寫：單聲道 32 kbps —— 5 分鐘 ≈ 1.2 MB。
        // AVAudioFile 的 processingFormat（mono float32）＝tap buffer
        // format，write(from:) 內建編碼，不繞 AVAudioConverter。
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("diary-recording-\(UUID().uuidString).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: monoFormat.sampleRate,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 32_000,
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings)

        // on-device 語音辨識：語言跟 app 語言；不支援 on-device（模擬器的
        // zh/ja 常見）→ 完全不辨識，speechActive = false。
        let language = Bundle.main.preferredLocalizations.first ?? "zh-Hant"
        var request: SFSpeechAudioBufferRecognitionRequest?
        // 1.13：呼叫端要求之外還要 TCC 真的核准（見 shouldUseSpeechRecognition）。
        if Self.shouldUseSpeechRecognition(
            requested: speechAuthorized, authorization: SFSpeechRecognizer.authorizationStatus()
        ) {
            let localeID = Self.recognizerLocaleIdentifier(forAppLanguage: language)
            if let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeID)),
               recognizer.isAvailable, recognizer.supportsOnDeviceRecognition {
                self.recognizer = recognizer
                request = Self.makeRecognitionRequest()
            }
        }

        // tap block 必須在 nonisolated context 形成：在這個 @MainActor
        // 函數裡直接寫 closure 會繼承 MainActor isolation，audio render
        // thread 回呼時 Swift 6 runtime 直接 SIGTRAP（同 requestPermissions
        // 的教訓）。tap 裝在 mixer 出口（mono）。
        // 1.11 修復批：file 進 writerBox，tap 只 capture 盒子——teardown
        // 置 nil 時 AVAudioFile 才 dealloc 得掉（flush moov 的唯一時機）。
        let writerBox = DiaryTapWriterBox(file: file)
        let recognitionBox = DiaryRecognitionBox(request: request)
        Self.installRecordingTap(
            on: mixer, format: monoFormat,
            writerBox: writerBox, recognitionBox: recognitionBox, service: self
        )

        engine.prepare()
        do {
            try engine.start()
        } catch {
            mixer.removeTap(onBus: 0)
            throw RecorderError.engineSetupFailed
        }

        self.engine = engine
        self.tapNode = mixer
        self.writerBox = writerBox
        self.fileURL = url
        self.recognitionRequest = request
        self.recognitionBox = recognitionBox
        self.speechActive = request != nil
        self.transcript = DiaryTranscriptAccumulator(language: language)
        self.recognitionGeneration &+= 1
        self.lastRotationAt = nil
        self.pendingRecognitionRestart = false
        self.partialText = ""
        self.elapsed = 0
        self.level = 0
        self.startDate = Date()
        self.state = .recording
        // 1.12.2：小孩講話不碰螢幕，30 秒自動鎖屏會中斷錄音——錄音期間停用
        // 自動鎖定（stopRecording／cancelRecording 恢復）。1.14：移到所有可能
        // throw 的步驟之後，啟動失敗不會留下「永不鎖屏」的殘留狀態。
        UIApplication.shared.isIdleTimerDisabled = true

        if let request, let recognizer {
            // 同 tap：resultHandler 在背景 queue 回呼，closure 必須在
            // nonisolated context 形成。
            recognitionTask = Self.startRecognitionTask(
                recognizer: recognizer, request: request,
                generation: recognitionGeneration, service: self
            )
        }

        // 中斷（來電等）→ 直接收尾保留已錄內容。
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleInterruption),
            name: AVAudioSession.interruptionNotification, object: session
        )
        // 1.13：輸入硬體取樣率／聲道數改變（插拔有線耳麥等）時 AVAudioEngine
        // 會**自行停止**並發這個通知——不接就會 UI 計時照走、檔案卻早已停寫。
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleEngineConfigurationChange),
            name: .AVAudioEngineConfigurationChange, object: engine
        )
        // 1.14：拔掉有線耳麥（oldDeviceUnavailable）→ 輸入裝置消失，照中斷處理
        // 收尾保留已錄內容；其他 route change（插上新裝置、自己設 category）忽略。
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleRouteChange),
            name: AVAudioSession.routeChangeNotification, object: session
        )
        // 1.14：media server 重啟後 engine／session 全部失效，同樣收尾。
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleMediaServicesReset),
            name: AVAudioSession.mediaServicesWereResetNotification, object: session
        )

        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.tick() }
        }
    }

    // MARK: 連續聽寫（停頓不中斷）

    /// 建一個新的 on-device 辨識 request。`addsPunctuation` 讓每段自帶
    /// 句末標點，接段時才不會糊成一串。
    private static func makeRecognitionRequest() -> SFSpeechAudioBufferRecognitionRequest {
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.requiresOnDeviceRecognition = true
        req.shouldReportPartialResults = true
        req.addsPunctuation = true
        return req
    }

    /// 辨識回呼統一入口（已 hop 回 main actor）。
    /// `generation` 不符＝舊任務的遲到回呼，直接丟棄。
    fileprivate func handleRecognition(
        generation: Int, text: String?, isFinal: Bool, failed: Bool
    ) {
        guard case .recording = state, generation == recognitionGeneration else { return }
        // isFinal＝辨識判定「這句說完了」，任務隨即結束；failed＝辨識端
        // 出錯（靜默逾時也走這裡）。兩者都要換手，否則後面說的話全丟。
        // `at:` 帶回呼時間（1.13）：短 partial 的首字修訂靠時間維度分辨。
        let needsRotation = transcript.apply(text: text, isFinal: isFinal, failed: failed, at: Date())
        partialText = transcript.transcript
        if needsRotation { rotateRecognition() }
    }

    /// 收下當前這段、換一個新的 request／task 繼續聽。
    /// 錄音與寫檔完全不受影響（tap 沒動過），使用者只會看到字幕繼續長。
    private func rotateRecognition() {
        recognitionGeneration &+= 1
        lastRotationAt = Date()

        recognitionRequest?.endAudio()
        recognitionTask?.cancel()
        recognitionTask = nil
        recognitionRequest = nil
        recognitionBox?.request = nil

        partialText = transcript.transcript

        // 不在這裡直接開新任務：停頓期間開了也只會立刻結束，變成空轉
        // 狂發請求。改成掛起，由 tick 在「聽到聲音」或「等滿 2 秒」時開。
        guard case .recording = state, recognizer != nil else { return }
        pendingRecognitionRestart = true
    }

    /// 開下一個辨識任務（由 tick 依 shouldStartNextRecognition 觸發）。
    private func startPendingRecognitionIfNeeded() {
        guard pendingRecognitionRestart, case .recording = state,
              let recognizer, recognizer.isAvailable else { return }
        let waited = lastRotationAt.map { Date().timeIntervalSince($0) } ?? .infinity
        guard Self.shouldStartNextRecognition(level: level, secondsSinceRotation: waited) else {
            return
        }
        pendingRecognitionRestart = false
        lastRotationAt = Date()
        let request = Self.makeRecognitionRequest()
        recognitionRequest = request
        recognitionBox?.request = request
        recognitionTask = Self.startRecognitionTask(
            recognizer: recognizer, request: request,
            generation: recognitionGeneration, service: self
        )
    }

    private func tick() {
        guard case .recording = state, let startDate else { return }
        elapsed = Date().timeIntervalSince(startDate)
        level = Self.normalizedLevel(fromPower: latestPower)
        startPendingRecognitionIfNeeded()
        if Self.hasReachedCap(elapsed: elapsed) {
            stopRecording()
        }
    }

    @objc private nonisolated func handleInterruption(_ note: Notification) {
        Task { @MainActor in
            guard case .recording = self.state else { return }
            self.stopRecording()
        }
    }

    /// 1.13：AVAudioEngineConfigurationChange——引擎已經自己停了（輸入硬體
    /// 取樣率／聲道數變更），tap 不會再有 render 回呼。處理＝照一般路徑
    /// 收尾保留已錄內容；時長由 stopRecording 以檔案實際音訊長度計算，
    /// 不會把引擎停掉之後的牆鐘時間灌進去。internal 供單元測試直呼。
    @objc nonisolated func handleEngineConfigurationChange(_ note: Notification) {
        Task { @MainActor in
            guard case .recording = self.state else { return }
            self.stopRecording()
        }
    }

    /// 1.14：route change——只處理輸入裝置消失（`.oldDeviceUnavailable`，例如
    /// 拔掉有線耳麥）；插上新裝置、category 變更等一律忽略。internal 供單元
    /// 測試直呼。
    @objc nonisolated func handleRouteChange(_ note: Notification) {
        guard let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
              AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable else { return }
        Task { @MainActor in
            guard case .recording = self.state else { return }
            self.stopRecording()
        }
    }

    /// 1.14：media services reset——audio server 重啟，engine／session 已失效，
    /// 照一般路徑收尾（teardown 對已死的引擎是 no-op，檔案照常驗證）。
    @objc nonisolated func handleMediaServicesReset(_ note: Notification) {
        Task { @MainActor in
            guard case .recording = self.state else { return }
            self.stopRecording()
        }
    }

    /// 入庫時長（1.13）：以驗證器從檔案量到的實際音訊長度為準——引擎中途
    /// 自停、teardown 延遲都不會灌水；量不到（理論上不會，validator 已保證
    /// duration > 0）才退回牆鐘 elapsed。
    nonisolated static func finalDuration(measured: TimeInterval?, elapsed: TimeInterval) -> TimeInterval {
        if let measured, measured.isFinite, measured > 0 { return measured }
        return max(elapsed, 0)
    }

    /// 收尾中（audio teardown 在背景跑）——UI 據此顯示停止鈕轉圈。
    private(set) var isFinishing = false

    /// cancel 收尾中（audio teardown 在背景跑）。cancel 對外／對 UI 是立即
    /// 生效（state 同步變 idle），這顆旗標只給呼叫端需要確定「背景的
    /// engine.stop／session 停用真的做完」時用（測試就是這種呼叫端：
    /// 緊接著開下一顆真 engine 前，先等這顆收乾淨，避免兩顆 engine
    /// 在真實硬體上疊在一起）。
    private(set) var isCancelling = false

    /// 帶著 audio 物件跨到背景 teardown 的箱子。main 端已放掉所有引用、
    /// 唯一持有權進箱，無並行存取 —— @unchecked Sendable 成立。
    private struct AudioTeardownBox: @unchecked Sendable {
        let engine: AVAudioEngine?
        let tapNode: AVAudioMixerNode?
        let writerBox: DiaryTapWriterBox?
        let url: URL?
    }

    /// 停止並產出結果（大圓停止鈕／5 分鐘自動停）。
    /// audio teardown（removeTap/engine.stop/setActive(false)）全部丟背景：
    /// 模擬器的 audio server RPC 每步可 timeout 30 秒（實測），真機偶爾
    /// 也有百毫秒級阻塞 —— 不能掛在 main thread 上。
    ///
    /// 1.11 修復批（blocker）：入庫前必過 DiaryAudioValidator。
    /// 釋放順序（順序即正確性）：
    /// 1. removeTap —— 不再有新的 render 回呼進 tap block；
    /// 2. engine.stop —— render thread 停下，in-flight 回呼結束；
    /// 3. writerBox.file = nil —— 此刻盒子是 AVAudioFile 唯一持有者
    ///    （tap block 只 capture 盒子），dealloc 同步發生、moov 落盤；
    /// 4. 之後才開始「重讀→驗證」輪詢（100ms 一輪、上限 3 秒）。
    /// 驗證**通過才入庫、才刪暫存檔**；超時仍不過 → 不入庫、原檔留在
    /// tmp 供診斷，state = .finalizeFailed（UI 給星寶重錄提示）。
    func stopRecording() {
        guard case .recording = state, !isFinishing else { return }
        isFinishing = true
        UIApplication.shared.isIdleTimerDisabled = false
        let duration = elapsed
        let text = partialText
        let box = detachForTeardown()

        Task.detached(priority: .userInitiated) {
            box.tapNode?.removeTap(onBus: 0)
            box.engine?.stop()
            box.writerBox?.file = nil   // 唯一持有者釋放 → dealloc → flush moov
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)

            var validated: DiaryValidatedAudio?
            if let url = box.url {
                validated = await DiaryAudioValidator.awaitValidatedRecording(at: url)
                if validated != nil {
                    // 只有驗證通過才刪原檔；反向永不成立。
                    try? FileManager.default.removeItem(at: url)
                } else {
                    // 原檔留在 tmp 供診斷／救援，僅記 log。
                    print("[DiaryRecorder] 音檔 finalize 驗證超時未過，原檔保留：\(url.lastPathComponent)")
                }
            }

            // 1.13：時長取檔案實際音訊長度（validator 用 AVAudioPlayer 量到的），
            // 不再直接用牆鐘 elapsed——引擎因硬體變更自停時兩者會差很多。
            let result = validated.map {
                DiaryRecordingResult(
                    audioData: $0.data,
                    duration: Self.finalDuration(measured: $0.duration, elapsed: duration),
                    text: text
                )
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isFinishing = false
                if let result {
                    self.state = .finished(result)
                } else {
                    self.state = .finalizeFailed
                }
            }
        }
    }

    /// 「先不要記」——丟棄本次錄音回 idle（teardown 一樣走背景）。
    /// 刪檔是本意（用戶明說不要）；釋放順序仍照規矩走，檔案先正常
    /// 關閉（dealloc）再刪，不對開著的檔案動手。
    /// 修復：idle 時呼叫（沒有 engine）不再背景動 AVAudioSession——先前
    /// 不管有沒有真的錄過都會呼叫 setActive(false, .notifyOthersOnDeactivation)，
    /// 會在使用者根本沒錄過音時，無端打斷其他 App 的背景播放（例如音樂）。
    /// 注意：這不是 DiaryRecorderServiceTests.testEngineConfigurationChange…
    /// 在 2026-09-23 上午全套偶發 finalizeFailed 的已知根因——獨立複驗把這段退回
    /// 修改前的版本全套跑 4 次仍全過，探針也顯示背景 setActive(false) 延遲落在
    /// 下一支測試的錄音區間時錄音照樣完成。那幾次失敗的根因未定位，目前推測是
    /// 主機高負載讓驗證器 3 秒逾時（2026-09-23 獨立複驗結論，見提交「更正 ee5f005 對錄音測試失敗的根因說明」）。
    func cancelRecording() {
        let box = detachForTeardown()
        UIApplication.shared.isIdleTimerDisabled = false   // 1.14：取消路徑也要還原
        partialText = ""
        transcript.reset()
        elapsed = 0
        level = 0
        isFinishing = false
        state = .idle
        guard box.engine != nil else { return }   // 沒錄過，session 從沒被動過——不必也不該碰
        isCancelling = true
        Task.detached(priority: .utility) { [weak self] in
            box.tapNode?.removeTap(onBus: 0)
            box.engine?.stop()
            box.writerBox?.file = nil
            if let url = box.url { try? FileManager.default.removeItem(at: url) }
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            await MainActor.run { self?.isCancelling = false }
        }
    }

    /// 再說一次：從 finished 回 idle（呼叫端再 startRecording）。
    func reset() {
        cancelRecording()
    }

    /// 同步部分的收尾：停 timer／observer／辨識，把 audio 物件的唯一
    /// 持有權裝箱交給背景 teardown。呼叫後 service 回到「無引擎」狀態。
    private func detachForTeardown() -> AudioTeardownBox {
        timer?.invalidate()
        timer = nil
        NotificationCenter.default.removeObserver(
            self, name: AVAudioSession.interruptionNotification, object: nil
        )
        NotificationCenter.default.removeObserver(
            self, name: .AVAudioEngineConfigurationChange, object: nil
        )
        NotificationCenter.default.removeObserver(
            self, name: AVAudioSession.routeChangeNotification, object: nil
        )
        NotificationCenter.default.removeObserver(
            self, name: AVAudioSession.mediaServicesWereResetNotification, object: nil
        )
        recognitionGeneration &+= 1   // 擋掉 teardown 後遲到的辨識回呼
        recognitionRequest?.endAudio()
        recognitionTask?.cancel()
        recognitionTask = nil
        recognitionRequest = nil
        recognitionBox?.request = nil
        recognitionBox = nil
        recognizer = nil
        let box = AudioTeardownBox(
            engine: engine, tapNode: tapNode, writerBox: writerBox, url: fileURL
        )
        engine = nil
        tapNode = nil
        writerBox = nil
        fileURL = nil
        latestPower = 0
        return box
    }

    /// 在 nonisolated context 安裝 inputNode tap：block 不綁任何 actor，
    /// realtime thread 回呼安全。只做寫檔＋餵辨識＋算音量三件事；
    /// `latestPower` 是 nonisolated(unsafe) 暫存，main 端 tick 讀取。
    ///
    /// 1.11 修復批：block **只 capture writerBox（盒），絕不 capture
    /// AVAudioFile 本體**——engine 對 tap block 的釋放時機沒有保證，
    /// 直接 capture 會讓 file 永不 dealloc、moov 永不落盤（1.10 壞檔
    /// 根因）。teardown 置 box.file = nil 才是 flush 的觸發點。
    private nonisolated static func installRecordingTap(
        on node: AVAudioNode,
        format: AVAudioFormat,
        writerBox: DiaryTapWriterBox,
        recognitionBox: DiaryRecognitionBox,
        service: DiaryRecorderService
    ) {
        node.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            try? writerBox.file?.write(from: buffer)
            // 盒內 request 會在停頓換手時被替換 —— tap 本身不重裝，
            // 換手瞬間不會漏音（寫檔那條路更完全不受影響）。
            recognitionBox.request?.append(buffer)
            service.latestPower = averagePower(of: buffer)
        }
    }

    /// 在 nonisolated context 啟動辨識任務：resultHandler 不綁 actor，
    /// 結果經 Task hop 回 main actor 交給 `handleRecognition`。
    ///
    /// 注意 error 不能再吞掉：靜默逾時會走 error 分支，吞掉就等於
    /// 字幕無聲凍住（1.11 TestFlight 實測回報的症狀）。
    private nonisolated static func startRecognitionTask(
        recognizer: SFSpeechRecognizer,
        request: SFSpeechAudioBufferRecognitionRequest,
        generation: Int,
        service: DiaryRecorderService
    ) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let failed = error != nil
            Task { @MainActor in
                service.handleRecognition(
                    generation: generation, text: text, isFinal: isFinal, failed: failed
                )
            }
        }
    }

    /// buffer RMS → dB。tap thread 呼叫，不碰任何 actor 狀態。
    private nonisolated static func averagePower(of buffer: AVAudioPCMBuffer) -> Float {
        guard let data = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return -160 }
        let n = Int(buffer.frameLength)
        var sum: Float = 0
        for i in 0..<n { sum += data[i] * data[i] }
        let rms = sqrt(sum / Float(n))
        return rms > 0 ? 20 * log10(rms) : -160
    }
}

// MARK: - 播放 wrapper（列表／詳情／編輯共用）

/// AVAudioPlayer 簡單 wrapper：播 DiaryEntry.audioData、進度 0…1、
/// 完播自動歸位。一頁一顆（@State 持有），不做全域單例。
@MainActor
@Observable
final class DiaryAudioPlayer: NSObject, AVAudioPlayerDelegate {
    private(set) var isPlaying = false
    private(set) var progress: Double = 0
    private(set) var currentTime: TimeInterval = 0
    /// 1.11 修復批：音檔打不開（資料損毀／解碼失敗／播放啟動失敗）。
    /// UI 據此顯示溫和錯誤卡（.diaryPlaybackErrorPresenter）——**不再
    /// 靜默吞掉**；1.10 finalize bug 留下的壞資料就是走到這裡。
    private(set) var loadFailed = false

    private var player: AVAudioPlayer?
    private var timer: Timer?
    private var observingInterruptions = false

    /// 開始播放（重複呼叫同筆資料＝暫停/續播 toggle）。
    func togglePlay(data: Data) {
        if let player, isPlaying {
            player.pause()
            isPlaying = false
            timer?.invalidate()
            Self.deactivateSessionAsync()
            return
        }
        if let player {
            // 續播
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
            try? AVAudioSession.sharedInstance().setActive(true)
            if player.play() {
                isPlaying = true
                startTimer()
            } else {
                loadFailed = true
            }
            return
        }
        // init 失敗（kAudioFileUnsupportedDataFormat 等）或空殼＝資料
        // 受傷——亮錯誤卡，不靜默。
        guard let newPlayer = try? AVAudioPlayer(data: data), newPlayer.duration > 0 else {
            loadFailed = true
            return
        }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        try? AVAudioSession.sharedInstance().setActive(true)
        newPlayer.delegate = self
        guard newPlayer.play() else {
            loadFailed = true
            return
        }
        player = newPlayer
        isPlaying = true
        startTimer()
        if !observingInterruptions {
            observingInterruptions = true
            NotificationCenter.default.addObserver(
                self, selector: #selector(handleInterruption),
                name: AVAudioSession.interruptionNotification, object: AVAudioSession.sharedInstance()
            )
        }
    }

    /// 1.14：來電等中斷——AVAudioPlayer 會自己暫停，這裡同步 UI 狀態（否則
    /// 播放鈕仍顯示播放中、進度 timer 空轉）並釋放 session。
    @objc nonisolated func handleInterruption(_ note: Notification) {
        guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              AVAudioSession.InterruptionType(rawValue: raw) == .began else { return }
        Task { @MainActor in
            guard self.isPlaying else { return }
            self.player?.pause()
            self.isPlaying = false
            self.timer?.invalidate()
            Self.deactivateSessionAsync()
        }
    }

    /// 1.14：播完／暫停／停止後釋放 audio session。`.playback` 不可混音，會把
    /// 使用者的音樂 app 壓下去；`notifyOthersOnDeactivation` 讓它恢復。
    /// setActive 在 main thread 會被系統警告可能卡 UI，丟背景做。
    private nonisolated static func deactivateSessionAsync() {
        Task.detached(priority: .utility) {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    /// 錯誤卡「好」按鈕／點背景關閉。
    func dismissLoadFailure() {
        loadFailed = false
    }

    func stop() {
        player?.stop()
        player = nil
        isPlaying = false
        progress = 0
        currentTime = 0
        timer?.invalidate()
        timer = nil
        Self.deactivateSessionAsync()
    }

    private func startTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let player = self.player else { return }
                self.currentTime = player.currentTime
                self.progress = player.duration > 0 ? player.currentTime / player.duration : 0
            }
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            self.isPlaying = false
            self.progress = 0
            self.currentTime = 0
            self.timer?.invalidate()
            self.timer = nil
            self.player = nil
            Self.deactivateSessionAsync()
        }
    }
}

// MARK: - 時長顯示

extension TimeInterval {
    /// 「N:NN」格式（0:41、2:07）——計時器與播放 pill 共用。
    var diaryClockString: String {
        let total = Int(self.rounded())
        return "\(total / 60):" + String(format: "%02d", total % 60)
    }
}
