import Foundation
import AVFoundation
import Speech
import Observation

// MARK: - 1.11 語音日記錄音＋即時辨識

/// 錄音狀態機：idle →（startRecording）→ recording →（stop / 3 分鐘自動停）
/// → finished(result)；「先不要記」= cancel → idle 並丟棄檔案。
enum DiaryRecorderState: Equatable {
    case idle
    case recording
    case finished(DiaryRecordingResult)
}

/// 一次錄音的完整產出：m4a 音檔＋實際時長＋辨識文字（不可辨識時為空）。
struct DiaryRecordingResult: Equatable {
    let audioData: Data
    let duration: TimeInterval
    let text: String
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
/// * 上限 3 分鐘自動停；audio level（RMS→dB 正規化）供波形動畫。
@MainActor
@Observable
final class DiaryRecorderService {

    // MARK: 對外狀態

    private(set) var state: DiaryRecorderState = .idle
    /// 錄音經過秒數（UI 計時）。
    private(set) var elapsed: TimeInterval = 0
    /// 0…1 正規化音量（波形動畫）。
    private(set) var level: Float = 0
    /// 即時字幕（partial results 滾動更新）。
    private(set) var partialText: String = ""
    /// 本次錄音是否有 on-device 辨識在跑（false → UI 顯示「錄好也聽得到喔」）。
    private(set) var speechActive: Bool = false

    /// 錄音上限（秒）。
    static let maxDuration: TimeInterval = 180

    // MARK: 內部

    private var engine: AVAudioEngine?
    /// 下混 mono 的 mixer（tap 掛在它身上，teardown 時要 removeTap）。
    private var tapNode: AVAudioMixerNode?
    private var audioFile: AVAudioFile?
    private var recognizer: SFSpeechRecognizer?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var timer: Timer?
    private var startDate: Date?
    private var fileURL: URL?
    /// tap thread 寫入、main thread 讀取的音量暫存。
    private nonisolated(unsafe) var latestPower: Float = 0

    // MARK: 權限

    /// 麥克風＋語音辨識權限（**首次點錄音鈕**才呼叫，冷啟動不彈）。
    /// 回傳：mic 是否可錄音、speech 是否可辨識。speech 拒絕不擋錄音。
    /// nonisolated：TCC 的授權 callback 在背景 queue 回呼——若 closure
    /// 繼承本 class 的 @MainActor isolation，Swift 6 runtime 的
    /// dispatch_assert_queue 會直接 SIGTRAP（實測）。
    nonisolated static func requestPermissions() async -> (mic: Bool, speech: Bool) {
        let mic = await AVAudioApplication.requestRecordPermission()
        let speech = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
        return (mic, speech)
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

    /// 是否已達 3 分鐘上限（自動停判定）。
    static func hasReachedCap(elapsed: TimeInterval) -> Bool {
        elapsed >= maxDuration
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

        // AAC .m4a 直寫：單聲道 32 kbps —— 3 分鐘 ≈ 720 KB。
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
        var request: SFSpeechAudioBufferRecognitionRequest?
        if speechAuthorized {
            let localeID = Self.recognizerLocaleIdentifier(
                forAppLanguage: Bundle.main.preferredLocalizations.first ?? "zh-Hant"
            )
            if let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeID)),
               recognizer.isAvailable, recognizer.supportsOnDeviceRecognition {
                let req = SFSpeechAudioBufferRecognitionRequest()
                req.requiresOnDeviceRecognition = true
                req.shouldReportPartialResults = true
                self.recognizer = recognizer
                request = req
            }
        }

        // tap block 必須在 nonisolated context 形成：在這個 @MainActor
        // 函數裡直接寫 closure 會繼承 MainActor isolation，audio render
        // thread 回呼時 Swift 6 runtime 直接 SIGTRAP（同 requestPermissions
        // 的教訓）。tap 裝在 mixer 出口（mono）。
        Self.installRecordingTap(on: mixer, format: monoFormat, file: file, request: request, service: self)

        engine.prepare()
        do {
            try engine.start()
        } catch {
            mixer.removeTap(onBus: 0)
            throw RecorderError.engineSetupFailed
        }

        self.engine = engine
        self.tapNode = mixer
        self.audioFile = file
        self.fileURL = url
        self.recognitionRequest = request
        self.speechActive = request != nil
        self.partialText = ""
        self.elapsed = 0
        self.level = 0
        self.startDate = Date()
        self.state = .recording

        if let request, let recognizer {
            // 同 tap：resultHandler 在背景 queue 回呼，closure 必須在
            // nonisolated context 形成。
            recognitionTask = Self.startRecognitionTask(
                recognizer: recognizer, request: request, service: self
            )
        }

        // 中斷（來電等）→ 直接收尾保留已錄內容。
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleInterruption),
            name: AVAudioSession.interruptionNotification, object: session
        )

        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.tick() }
        }
    }

    private func tick() {
        guard case .recording = state, let startDate else { return }
        elapsed = Date().timeIntervalSince(startDate)
        level = Self.normalizedLevel(fromPower: latestPower)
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

    /// 收尾中（audio teardown 在背景跑）——UI 據此顯示停止鈕轉圈。
    private(set) var isFinishing = false

    /// 帶著 audio 物件跨到背景 teardown 的箱子。main 端已放掉所有引用、
    /// 唯一持有權進箱，無並行存取 —— @unchecked Sendable 成立。
    private struct AudioTeardownBox: @unchecked Sendable {
        let engine: AVAudioEngine?
        let tapNode: AVAudioMixerNode?
        var file: AVAudioFile?
        let url: URL?
    }

    /// 停止並產出結果（大圓停止鈕／3 分鐘自動停）。
    /// audio teardown（removeTap/engine.stop/setActive(false)）全部丟背景：
    /// 模擬器的 audio server RPC 每步可 timeout 30 秒（實測），真機偶爾
    /// 也有百毫秒級阻塞 —— 不能掛在 main thread 上。
    func stopRecording() {
        guard case .recording = state, !isFinishing else { return }
        isFinishing = true
        let duration = elapsed
        let text = partialText
        let box = detachForTeardown()

        Task.detached(priority: .userInitiated) {
            var box = box
            box.tapNode?.removeTap(onBus: 0)
            box.engine?.stop()
            box.file = nil   // AVAudioFile 釋放時 flush header
            var data = Data()
            if let url = box.url {
                data = (try? Data(contentsOf: url)) ?? Data()
                try? FileManager.default.removeItem(at: url)
            }
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            let result = DiaryRecordingResult(audioData: data, duration: duration, text: text)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isFinishing = false
                self.state = .finished(result)
            }
        }
    }

    /// 「先不要記」——丟棄本次錄音回 idle（teardown 一樣走背景）。
    func cancelRecording() {
        let box = detachForTeardown()
        partialText = ""
        elapsed = 0
        level = 0
        isFinishing = false
        state = .idle
        Task.detached(priority: .utility) {
            var box = box
            box.tapNode?.removeTap(onBus: 0)
            box.engine?.stop()
            box.file = nil
            if let url = box.url { try? FileManager.default.removeItem(at: url) }
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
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
        recognitionRequest?.endAudio()
        recognitionTask?.cancel()
        recognitionTask = nil
        recognitionRequest = nil
        recognizer = nil
        let box = AudioTeardownBox(
            engine: engine, tapNode: tapNode, file: audioFile, url: fileURL
        )
        engine = nil
        tapNode = nil
        audioFile = nil
        fileURL = nil
        latestPower = 0
        return box
    }

    /// 在 nonisolated context 安裝 inputNode tap：block 不綁任何 actor，
    /// realtime thread 回呼安全。只做寫檔＋餵辨識＋算音量三件事；
    /// `latestPower` 是 nonisolated(unsafe) 暫存，main 端 tick 讀取。
    private nonisolated static func installRecordingTap(
        on node: AVAudioNode,
        format: AVAudioFormat,
        file: AVAudioFile,
        request: SFSpeechAudioBufferRecognitionRequest?,
        service: DiaryRecorderService
    ) {
        node.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            try? file.write(from: buffer)
            request?.append(buffer)
            service.latestPower = averagePower(of: buffer)
        }
    }

    /// 在 nonisolated context 啟動辨識任務：resultHandler 不綁 actor，
    /// partial results 經 Task hop 回 main actor 更新字幕。
    private nonisolated static func startRecognitionTask(
        recognizer: SFSpeechRecognizer,
        request: SFSpeechAudioBufferRecognitionRequest,
        service: DiaryRecorderService
    ) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, _ in
            guard let result else { return }
            let text = result.bestTranscription.formattedString
            Task { @MainActor in
                guard case .recording = service.state else { return }
                service.partialText = text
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

    private var player: AVAudioPlayer?
    private var timer: Timer?

    /// 開始播放（重複呼叫同筆資料＝暫停/續播 toggle）。
    func togglePlay(data: Data) {
        if let player, isPlaying {
            player.pause()
            isPlaying = false
            timer?.invalidate()
            return
        }
        if let player {
            // 續播
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
            try? AVAudioSession.sharedInstance().setActive(true)
            player.play()
            isPlaying = true
            startTimer()
            return
        }
        guard let newPlayer = try? AVAudioPlayer(data: data) else { return }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        try? AVAudioSession.sharedInstance().setActive(true)
        newPlayer.delegate = self
        newPlayer.play()
        player = newPlayer
        isPlaying = true
        startTimer()
    }

    func stop() {
        player?.stop()
        player = nil
        isPlaying = false
        progress = 0
        currentTime = 0
        timer?.invalidate()
        timer = nil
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
