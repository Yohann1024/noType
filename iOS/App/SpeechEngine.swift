import Foundation
import AVFoundation
import Speech
import UIKit

/// 极简清脆提示音 + 轻触觉反馈
enum Feedback {
    private static var cache: [String: Data] = [:]
    private static var active: [AVAudioPlayer] = []

    static func play(_ name: String) {
        let s = AppStore.shared.settings
        if s.haptics {
            let style: UIImpactFeedbackGenerator.FeedbackStyle = (name == "crisp_start") ? .medium : .light
            UIImpactFeedbackGenerator(style: style).impactOccurred()
        }
        guard s.sounds else { return }
        let data: Data?
        if let cached = cache[name] {
            data = cached
        } else if let url = Bundle.main.url(forResource: name, withExtension: "wav"),
                  let d = try? Data(contentsOf: url) {
            cache[name] = d
            data = d
        } else {
            data = nil
        }
        guard let data, let p = try? AVAudioPlayer(data: data) else { return }
        p.volume = 0.85
        p.prepareToPlay()
        active.append(p)
        p.play()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            active.removeAll { $0 === p }
        }
    }

    static func start() { play("crisp_start") }
    static func stop() { play("crisp_stop") }
    static func cancel() { play("crisp_cancel") }
}

/// iOS 语音采集与识别引擎：
/// - 采用「单常驻 AVAudioEngine + 门控 Tap」架构（对标 Typeless / Wispr Flow iOS）：
///   前台激活保活时一次性打开 inputNode 并保持低功耗运行，后台录音时不再新建/重启音频引擎，彻底避免 iOS 后台 avfaudio error 2003329396！
/// - 支持 Apple 设备端离线实时流式识别（SFSpeechRecognizer，0 延迟出实时字幕）
/// - 同时录制 16kHz WAV 缓冲（用于切换 Cohere 云端 API 时直接上传）
final class SpeechEngine: NSObject, ObservableObject {
    private var engine: AVAudioEngine?
    private var tapInstalled = false
    private var converter: AVAudioConverter?
    private let outFmt = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!

    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var speechRecognizer: SFSpeechRecognizer?

    private var pcmData = Data()
    private let stateLock = NSLock()
    private var startedAt = Date()
    private var _isRecording = false
    private(set) var latestTranscript = ""

    private var heartbeatTimer: Timer?
    private var interruptionObserver: NSObjectProtocol?
    private var routeChangeObserver: NSObjectProtocol?
    @Published private(set) var isSessionArmed = false

    var isRecording: Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        return _isRecording
    }

    override init() {
        super.init()
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self, self.isSessionArmed else { return }
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            if type == .ended {
                // 微信听语音/接电话结束后，尝试恢复常驻音频引擎；若系统不允许后台恢复则标记未保活以便下次优雅重连
                do {
                    try AVAudioSession.sharedInstance().setActive(true)
                    if let eng = self.engine, !eng.isRunning {
                        try eng.start()
                    }
                    self.publishArmedState(true)
                } catch {
                    self.markBackgroundLost()
                }
            }
        }
        routeChangeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self, self.isSessionArmed else { return }
            guard let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: raw),
                  reason == .oldDeviceUnavailable || reason == .newDeviceAvailable else { return }
            // 蓝牙耳机连上或断开后重建单引擎（若在后台失败则优雅标记未保活）
            if !self.isRecording {
                do {
                    try self.rebuildPersistentEngine()
                    self.publishArmedState(true)
                } catch {
                    self.markBackgroundLost()
                }
            }
        }
    }

    deinit {
        if let obs = interruptionObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = routeChangeObserver { NotificationCenter.default.removeObserver(obs) }
    }

    var onLevel: ((Float) -> Void)?
    var onPartialText: ((String) -> Void)?

    static func requestPermissions() async -> (mic: Bool, speech: Bool) {
        let mic = await AVAudioApplication.requestRecordPermission()
        let speech = await withCheckedContinuation { cont in
            SFSpeechRecognizer.requestAuthorization { status in
                cont.resume(returning: status == .authorized)
            }
        }
        return (mic, speech)
    }

    static var micAuthorized: Bool {
        AVAudioApplication.shared.recordPermission == .granted
    }

    static var speechAuthorized: Bool {
        SFSpeechRecognizer.authorizationStatus() == .authorized
    }

    private func publishArmedState(_ armed: Bool) {
        isSessionArmed = armed
        SharedBridge.updateState(notify: true) {
            $0.sessionArmed = armed
            $0.armedHeartbeat = armed ? Date().timeIntervalSince1970 : 0
        }
    }

    private func markBackgroundLost() {
        heartbeatTimer?.invalidate()
        heartbeatTimer = nil
        teardownEngine()
        publishArmedState(false)
    }

    private func teardownEngine() {
        if let eng = engine {
            if tapInstalled {
                eng.inputNode.removeTap(onBus: 0)
                tapInstalled = false
            }
            eng.stop()
        }
        engine = nil
        converter = nil
    }

    /// 构建并启动单一常驻 AVAudioEngine（同时持有静音保活输出 + 门控麦克风输入 Tap）
    private func rebuildPersistentEngine() throws {
        teardownEngine()

        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .measurement, options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothHFP])
        try session.setActive(true)

        let eng = AVAudioEngine()

        // 1. 静音保活输出节点（确保 App 切到后台时音频会话持续在线）
        let keepFmt = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
        let src = AVAudioSourceNode(format: keepFmt) { _, _, _, audioBufferList -> OSStatus in
            let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
            for buf in abl {
                if let ptr = buf.mData { memset(ptr, 0, Int(buf.mDataByteSize)) }
            }
            return noErr
        }
        eng.attach(src)
        eng.connect(src, to: eng.mainMixerNode, format: keepFmt)
        eng.mainMixerNode.outputVolume = 0

        // 2. 在前台一次性挂好门控输入 Tap；未录音时零开销直接 return，后台开始录音时无需再碰硬件/会话！
        let input = eng.inputNode
        let inFmt = input.outputFormat(forBus: 0)
        guard inFmt.sampleRate > 0, inFmt.channelCount > 0 else {
            throw AIServiceError(message: "无法获取麦克风输入")
        }
        let conv = AVAudioConverter(from: inFmt, to: outFmt)
        converter = conv

        input.installTap(onBus: 0, bufferSize: 1024, format: inFmt) { [weak self] buf, _ in
            guard let self else { return }
            self.stateLock.lock()
            let active = self._isRecording
            let req = self.recognitionRequest
            self.stateLock.unlock()
            guard active else { return }

            req?.append(buf)

            if let ch = buf.floatChannelData, buf.frameLength > 0 {
                let n = Int(buf.frameLength)
                let ptr = UnsafeBufferPointer(start: ch[0], count: n)
                var sum: Float = 0
                for v in ptr { sum += v * v }
                let rms = (sum / Float(n)).squareRoot()
                DispatchQueue.main.async { self.onLevel?(rms) }
            }

            if let conv {
                let cap = AVAudioFrameCount(Double(buf.frameLength) * 16000.0 / inFmt.sampleRate) + 64
                if let out = AVAudioPCMBuffer(pcmFormat: self.outFmt, frameCapacity: cap) {
                    var fed = false
                    var err: NSError?
                    conv.convert(to: out, error: &err) { _, status in
                        if fed { status.pointee = .noDataNow; return nil }
                        fed = true
                        status.pointee = .haveData
                        return buf
                    }
                    if let ch16 = out.int16ChannelData, out.frameLength > 0 {
                        let samples = UnsafeBufferPointer(start: ch16[0], count: Int(out.frameLength))
                        self.stateLock.lock()
                        self.pcmData.append(Data(buffer: samples))
                        self.stateLock.unlock()
                    }
                }
            }
        }
        tapInstalled = true

        eng.prepare()
        try eng.start()
        engine = eng
    }

    /// 激活后台语音会话（激活后切到微信等任意 App，在 noType 键盘里可无限次免跳转直接录音上屏）
    func armBackgroundSession() throws {
        if engine?.isRunning != true || !tapInstalled {
            try rebuildPersistentEngine()
        }
        publishArmedState(true)

        heartbeatTimer?.invalidate()
        heartbeatTimer = Timer.scheduledTimer(withTimeInterval: 4.0, repeats: true) { [weak self] _ in
            guard let self, self.isSessionArmed else { return }
            let alive = (self.engine?.isRunning == true)
            if alive {
                SharedBridge.updateState(notify: false) {
                    $0.sessionArmed = true
                    $0.armedHeartbeat = Date().timeIntervalSince1970
                }
            } else {
                self.markBackgroundLost()
            }
        }
    }

    func disarmBackgroundSession() {
        heartbeatTimer?.invalidate()
        heartbeatTimer = nil
        stopRecognitionOnly()
        teardownEngine()
        publishArmedState(false)
    }

    func startRecording(language: String, useAppleASR: Bool, hints: [String] = []) throws {
        stopRecognitionOnly()

        // 核心优化：如果常驻引擎已在运行，直接复用现有输入流（0 延迟、不触发 iOS 后台 avfaudio 2003329396）
        if engine?.isRunning != true || !tapInstalled {
            do {
                try rebuildPersistentEngine()
            } catch {
                markBackgroundLost()
                throw AIServiceError(message: "后台语音已被系统暂停，请再点一次重新激活")
            }
        }

        stateLock.lock()
        pcmData = Data()
        stateLock.unlock()
        latestTranscript = ""
        startedAt = Date()

        var newReq: SFSpeechAudioBufferRecognitionRequest? = nil
        if useAppleASR {
            let loc = Locale(identifier: language)
            let recognizer = SFSpeechRecognizer(locale: loc) ?? SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))
            guard let recognizer, recognizer.isAvailable else {
                throw AIServiceError(message: "iPhone 语音识别服务暂不可用，请检查系统语音识别权限")
            }
            speechRecognizer = recognizer

            let req = SFSpeechAudioBufferRecognitionRequest()
            req.shouldReportPartialResults = true
            req.addsPunctuation = true
            req.contextualStrings = Array(hints.prefix(100))
            if recognizer.supportsOnDeviceRecognition {
                req.requiresOnDeviceRecognition = true
            }
            newReq = req

            recognitionTask = recognizer.recognitionTask(with: req) { [weak self] result, _ in
                guard let self, let result else { return }
                let text = result.bestTranscription.formattedString
                self.latestTranscript = text
                DispatchQueue.main.async {
                    self.onPartialText?(text)
                }
            }
        }

        stateLock.lock()
        recognitionRequest = newReq
        _isRecording = true
        stateLock.unlock()
    }

    func stopRecording() async -> (transcript: String, wav: Data, duration: Double) {
        let dur = Date().timeIntervalSince(startedAt)

        stateLock.lock()
        _isRecording = false
        let req = recognitionRequest
        stateLock.unlock()

        req?.endAudio()

        // 给 Apple 离线识别器 220ms 收尾最后一个词
        if recognitionTask != nil {
            try? await Task.sleep(nanoseconds: 220_000_000)
        }
        let finalTranscript = latestTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        stopRecognitionOnly()

        // 若未开启后台保活，录音完毕释放音频引擎；若已保活，继续保持运行供下一次免跳转直录！
        if !isSessionArmed {
            teardownEngine()
        }

        stateLock.lock()
        let pcm = pcmData
        pcmData = Data()
        stateLock.unlock()

        return (finalTranscript, Self.makeWAV(pcm: pcm, sampleRate: 16000), dur)
    }

    func cancelRecording() {
        stopRecognitionOnly()
        if !isSessionArmed {
            teardownEngine()
        }
    }

    private func stopRecognitionOnly() {
        stateLock.lock()
        _isRecording = false
        let req = recognitionRequest
        recognitionRequest = nil
        stateLock.unlock()

        req?.endAudio()
        recognitionTask?.cancel()
        recognitionTask = nil
    }

    private static func makeWAV(pcm: Data, sampleRate: Int) -> Data {
        // Whisper Mode 自适应耳语增益 + 首尾静音裁剪（对 Cohere 云端转写生效）
        let processed = enhanceQuietPCM(pcm: pcm, sampleRate: sampleRate)
        var d = Data()
        func u32(_ v: Int) { var x = UInt32(v).littleEndian; d.append(Data(bytes: &x, count: 4)) }
        func u16(_ v: Int) { var x = UInt16(v).littleEndian; d.append(Data(bytes: &x, count: 2)) }
        d.append("RIFF".data(using: .ascii)!); u32(36 + processed.count)
        d.append("WAVEfmt ".data(using: .ascii)!); u32(16); u16(1); u16(1); u32(sampleRate); u32(sampleRate * 2); u16(2); u16(16)
        d.append("data".data(using: .ascii)!); u32(processed.count)
        d.append(processed)
        return d
    }

    private static func enhanceQuietPCM(pcm: Data, sampleRate: Int) -> Data {
        let count = pcm.count / 2
        guard count > 0 else { return pcm }
        var samples = [Int16](repeating: 0, count: count)
        _ = samples.withUnsafeMutableBytes { pcm.copyBytes(to: $0) }
        var maxPeak: Float = 0
        for s in samples {
            let av = abs(Float(s) / 32768.0)
            if av > maxPeak { maxPeak = av }
        }
        if maxPeak < 0.14 && maxPeak > 0.006 {
            let gain = min(9.0, 0.55 / maxPeak)
            for i in 0..<count {
                let scaled = (Float(samples[i]) / 32768.0) * gain
                let limited = scaled / (1.0 + abs(scaled) * 0.25)
                samples[i] = Int16(max(-0.98, min(0.98, limited)) * 32767.0)
            }
            return samples.withUnsafeBytes { Data($0) }
        }
        return pcm
    }
}
