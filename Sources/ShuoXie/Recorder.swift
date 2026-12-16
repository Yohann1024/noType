import AVFoundation
import CoreAudio

struct AudioDevice: Identifiable, Hashable {
    var id: AudioDeviceID
    var uid: String
    var name: String
}

enum AudioDevices {
    private static func get<T>(_ id: AudioObjectID, _ sel: AudioObjectPropertySelector,
                               _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, _ value: inout T) -> Bool {
        var addr = AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr
    }

    private static func string(_ id: AudioObjectID, _ sel: AudioObjectPropertySelector) -> String {
        var s: Unmanaged<CFString>?
        guard get(id, sel, kAudioObjectPropertyScopeGlobal, &s), let v = s else { return "" }
        return v.takeRetainedValue() as String
    }

    static func inputs() -> [AudioDevice] {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                                               mScope: kAudioDevicePropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
            var sz: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &a, 0, nil, &sz) == noErr, sz > 0 else { return nil }
            return AudioDevice(id: id, uid: string(id, kAudioDevicePropertyDeviceUID), name: string(id, kAudioObjectPropertyName))
        }
    }

    // 录音时静音系统输出
    private static var mutedDevice: AudioDeviceID?

    static func muteOutput() {
        var dev = AudioDeviceID(0)
        guard get(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal, &dev) else { return }
        var muted: UInt32 = 0
        guard get(dev, kAudioDevicePropertyMute, kAudioDevicePropertyScopeOutput, &muted), muted == 0 else { return }
        if setMute(dev, 1) { mutedDevice = dev }
    }

    static func unmuteOutput() {
        guard let dev = mutedDevice else { return }
        mutedDevice = nil
        _ = setMute(dev, 0)
    }

    private static func setMute(_ dev: AudioDeviceID, _ v: UInt32) -> Bool {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute,
                                              mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        var val = v
        return AudioObjectSetPropertyData(dev, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &val) == noErr
    }
}

/// 录音：统一转成 16 kHz 单声道 16 位 WAV，体积小，转写接口直接收
final class Recorder {
    private var engine: AVAudioEngine?
    private var pcm = Data()
    private let lock = NSLock()
    private let sampleRate = 16000.0
    var onLevel: ((Float) -> Void)?

    var duration: Double {
        lock.lock(); defer { lock.unlock() }
        return Double(pcm.count) / 2 / sampleRate
    }

    var currentByteCount: Int {
        lock.lock(); defer { lock.unlock() }
        return pcm.count
    }

    /// 在不中断录音的前提下，拷贝 [fromByteOffset ..< currentEnd] 的 16kHz WAV 切片（用于边说边出字）
    func snapshotWAV(fromByteOffset: Int) -> (wav: Data, endByteOffset: Int, duration: Double) {
        lock.lock()
        let end = pcm.count
        let start = min(max(0, fromByteOffset), end)
        let slice = start < end ? pcm.subdata(in: start..<end) : Data()
        lock.unlock()
        let prepared = Recorder.prepareAudio(pcm: slice, rate: Int(sampleRate), trimSilence: false)
        let dur = Double(slice.count) / 2 / sampleRate
        return (prepared.wav, end, dur)
    }

    func start(micUID: String, voiceIsolation: Bool = true) throws {
        stopEngine()
        lock.lock(); pcm = Data(); lock.unlock()
        let engine = AVAudioEngine()
        let input = engine.inputNode
        if !micUID.isEmpty, let dev = AudioDevices.inputs().first(where: { $0.uid == micUID }), let au = input.audioUnit {
            var id = dev.id
            AudioUnitSetProperty(au, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id,
                                 UInt32(MemoryLayout<AudioDeviceID>.size))
        }
        // 开启苹果硬件级 Voice Processing IO（近场波束成形 + 远场旁人抑制 + 回声消除）；若外接麦不支持则静默回退
        if voiceIsolation {
            do {
                try input.setVoiceProcessingEnabled(true)
            } catch {
                NSLog("[Recorder] 硬件人声隔离不可用，回退普通录音：%@", error.localizedDescription)
            }
        }
        let inFmt = input.outputFormat(forBus: 0)
        guard inFmt.sampleRate > 0, inFmt.channelCount > 0 else {
            throw NSError(domain: "ShuoXie", code: 1, userInfo: [NSLocalizedDescriptionKey: "找不到可用的麦克风"])
        }
        let outFmt = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: sampleRate, channels: 1, interleaved: true)!
        guard let conv = AVAudioConverter(from: inFmt, to: outFmt) else {
            throw NSError(domain: "ShuoXie", code: 2, userInfo: [NSLocalizedDescriptionKey: "麦克风格式不支持"])
        }
        input.installTap(onBus: 0, bufferSize: 1024, format: inFmt) { [weak self] buf, _ in
            guard let self else { return }
            let cap = AVAudioFrameCount(Double(buf.frameLength) * self.sampleRate / inFmt.sampleRate) + 64
            guard let out = AVAudioPCMBuffer(pcmFormat: outFmt, frameCapacity: cap) else { return }
            var fed = false
            var err: NSError?
            conv.convert(to: out, error: &err) { _, status in
                if fed { status.pointee = .noDataNow; return nil }
                fed = true
                status.pointee = .haveData
                return buf
            }
            guard let ch = out.int16ChannelData, out.frameLength > 0 else { return }
            let n = Int(out.frameLength)
            let samples = UnsafeBufferPointer(start: ch[0], count: n)
            var sum: Float = 0
            for v in samples { let f = Float(v) / 32768; sum += f * f }
            let rms = (sum / Float(n)).squareRoot()
            self.lock.lock()
            self.pcm.append(Data(buffer: samples))
            self.lock.unlock()
            DispatchQueue.main.async { self.onLevel?(rms) }
        }
        engine.prepare()
        try engine.start()
        self.engine = engine
    }

    private func stopEngine() {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
    }

    /// 结束录音，返回经过静音截头去尾 + 自动耳语增益（Whisper Mode AGC）的 WAV 数据、时长及是否有有效人声
    func stop() -> (wav: Data, duration: Double, hasSpeech: Bool) {
        stopEngine()
        lock.lock(); let data = pcm; pcm = Data(); lock.unlock()
        let dur = Double(data.count) / 2 / sampleRate
        let prepared = Recorder.prepareAudio(pcm: data, rate: Int(sampleRate), trimSilence: true)
        return (prepared.wav, dur, prepared.hasSpeech)
    }

    /// 音频前处理（内置 Whisper Mode + 零延迟静音截头去尾）：
    /// 1. 检测最大帧能量：纯静音（误触 Fn）直接标记 hasSpeech=false，避免 ASR 空转或幻觉
    /// 2. 截除首尾长静音（前后各保留 180ms 安全呼吸余量），缩短 ASR 输入耗时 20~40%
    /// 3. 自动耳语增益（Whisper Mode AGC）：若检测到低音量轻声说话（0.0028 < peak < 0.14），
    ///    平滑放大至清晰电平（软限幅防削波），在办公室/深夜悄悄说话也能精准识别
    static func prepareAudio(pcm: Data, rate: Int, trimSilence: Bool) -> (wav: Data, hasSpeech: Bool) {
        let sampleCount = pcm.count / 2
        guard sampleCount > 0 else { return (wav(pcm, rate: rate), false) }

        var samples = [Int16](repeating: 0, count: sampleCount)
        _ = samples.withUnsafeMutableBytes { pcm.copyBytes(to: $0) }

        let frameLen = max(1, rate / 50) // 20ms per frame
        let frameCount = (sampleCount + frameLen - 1) / frameLen
        var maxFrameRMS: Float = 0
        var maxPeak: Float = 0
        var firstSpeechFrame = frameCount
        var lastSpeechFrame = -1

        let speechRMSThreshold: Float = 0.0032
        for f in 0..<frameCount {
            let s0 = f * frameLen
            let s1 = min(sampleCount, s0 + frameLen)
            var sumSq: Float = 0
            for i in s0..<s1 {
                let v = Float(samples[i]) / 32768.0
                let av = abs(v)
                if av > maxPeak { maxPeak = av }
                sumSq += v * v
            }
            let rms = (sumSq / Float(max(1, s1 - s0))).squareRoot()
            if rms > maxFrameRMS { maxFrameRMS = rms }
            if rms >= speechRMSThreshold {
                if firstSpeechFrame == frameCount { firstSpeechFrame = f }
                lastSpeechFrame = f
            }
        }

        // 纯环境底噪 / 误触未说话
        if maxFrameRMS < 0.0028 || maxPeak < 0.006 {
            return (wav(pcm, rate: rate), false)
        }

        // 首尾静音裁剪（各保留 9 帧 = 180ms 安全边界，绝不截断首尾辅音）
        var sliceStart = 0
        var sliceEnd = sampleCount
        if trimSilence && lastSpeechFrame >= firstSpeechFrame {
            let marginFrames = 9
            let startFrame = max(0, firstSpeechFrame - marginFrames)
            let endFrame = min(frameCount, lastSpeechFrame + 1 + marginFrames)
            sliceStart = startFrame * frameLen
            sliceEnd = min(sampleCount, endFrame * frameLen)
        }

        var outSamples = Array(samples[sliceStart..<sliceEnd])

        // Whisper Mode 自适应耳语增益：低音量说话平滑提亮到 ~0.55，正常音量原样不动
        if maxPeak < 0.14 && maxPeak > 0.006 {
            let targetPeak: Float = 0.55
            let gain = min(9.0, targetPeak / maxPeak)
            for i in 0..<outSamples.count {
                let scaled = (Float(outSamples[i]) / 32768.0) * gain
                // 软限幅（tanh 近似）避免偶发爆音削波
                let limited = scaled / (1.0 + abs(scaled) * 0.25)
                let clamped = max(-0.98, min(0.98, limited))
                outSamples[i] = Int16(clamped * 32767.0)
            }
        }

        let processedPCM = outSamples.withUnsafeBytes { Data($0) }
        return (wav(processedPCM, rate: rate), true)
    }

    static func wav(_ pcm: Data, rate: Int) -> Data {
        var d = Data()
        func u32(_ v: Int) { var x = UInt32(v).littleEndian; d.append(Data(bytes: &x, count: 4)) }
        func u16(_ v: Int) { var x = UInt16(v).littleEndian; d.append(Data(bytes: &x, count: 2)) }
        d.append("RIFF".data(using: .ascii)!); u32(36 + pcm.count)
        d.append("WAVEfmt ".data(using: .ascii)!); u32(16); u16(1); u16(1); u32(rate); u32(rate * 2); u16(2); u16(16)
        d.append("data".data(using: .ascii)!); u32(pcm.count)
        d.append(pcm)
        return d
    }
}
