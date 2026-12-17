import AppKit
import AVFoundation
import Combine

/// 一次语音输入的全过程：录音 → 转写（本地 MLX / 云端 Cohere）→ 润色/翻译/问答 → 输入到光标处 → 监听纠正自动学习
final class Controller {
    enum State { case idle, recording, processing }
    private(set) var state = State.idle {
        didSet {
            hotkeys.processing = state == .processing
            if state == .idle, queued != nil { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.startQueued() } }
        }
    }
    /// 上一句还在整理时又按了快捷键：记下来，一整理完马上开始录
    private var queued: (mode: Mode, handsFree: Bool)?

    private func startQueued() {
        guard state == .idle, let q = queued else { return }
        queued = nil
        start(q.mode)
        if q.handsFree, state == .recording { handle(.handsFree) }
    }

    let hotkeys = HotkeyManager()
    private var settingsSync: AnyCancellable?
    let overlay = Overlay()
    let answerCard = AnswerCard()
    @MainActor private(set) lazy var island = Island()
    private let recorder = Recorder()
    private var mode = Mode.dictate
    private var app = ""
    private var targetApp: NSRunningApplication?
    private var inputContext = InputContext()
    private var round = 0
    private var selectionTask: Task<String, Never>?
    private var work: Task<Void, Never>?
    private var streamTask: Task<Void, Never>?
    private var activeCommitTask: Task<Void, Never>?
    private var muteWork: DispatchWorkItem?
    private var stopSoundWork: DispatchWorkItem?

    // 边说边出字（实时流式听写）状态
    private var isLiveStreamingActive = false
    private var chunkStartByte = 0
    private var hasSpokenInChunk = false
    private var lastSpeechAt = Date.distantPast
    private var streamedRawParts: [String] = []
    private var streamedOutParts: [String] = []

    private var maxSeconds: Double {
        // 本地模型自动按静音切片，无 25MB 限制；云端 Cohere 单文件上限 25MB（约 12 分钟）
        st.settings.asrBackend == .local ? 3600.0 : 720.0
    }

    private var st: AppState { AppState.shared }

    init() {
        hotkeys.handler = { [weak self] a in self?.handle(a) }
        hotkeys.update(AppState.shared.settings)
        settingsSync = AppState.shared.$settings.sink { [weak self] in self?.hotkeys.update($0) }
        TextIO.limitWait()
        hotkeys.onSubmitKey = { CorrectionMonitor.shared.captureBeforeSubmit() }
        overlay.model.onCancel = { [weak self] in self?.cancel(silent: false) }
        overlay.model.onConfirm = { [weak self] in self?.finish() }
        recorder.onLevel = { [weak self] lv in
            guard let self, self.state == .recording else { return }
            self.overlay.model.push(level: lv)
            if self.mode == .ask, let v = self.overlay.model.levels.last { MainActor.assumeIsolated { self.island.model.push(v) } }
            let secs = Int(self.recorder.duration)
            if self.overlay.model.elapsedSeconds != secs {
                self.overlay.model.elapsedSeconds = secs
            }
            if self.isLiveStreamingActive && lv >= 0.010 {
                self.hasSpokenInChunk = true
                self.lastSpeechAt = Date()
            }
            if self.recorder.duration > self.maxSeconds { self.finish() }
        }
        LearningEngine.shared.onLearned = { [weak self] n in
            DispatchQueue.main.async { self?.notify(.learned(n), seconds: 4.2) }
        }
        MemoryAssistant.shared.onActionToast = { [weak self] msg in
            DispatchQueue.main.async { self?.notify(.message(msg, isError: false), seconds: 3.6) }
        }
        LocalASR.shared.onModelSwitched = { [weak self] name in
            DispatchQueue.main.async { self?.notify(.message("新模型下好了，已换上 \(name)", isError: false), seconds: 3.6) }
        }
        overlay.redirect = { [weak self] s in
            guard let self else { return false }
            return MainActor.assumeIsolated { self.islandShows(s) }
        }
        MainActor.assumeIsolated {
            island.onCancel = { [weak self] in self?.cancel(silent: false) }
            island.onFinish = { [weak self] in self?.finish() }
        }
        overlay.model.onUndoLearned = { [weak self] n in
            // 只撤掉刚学到的这个词；很早就在词典里的词不动
            AppState.shared.dictionary.removeAll { $0.word == n.word && $0.autoLearned && Date().timeIntervalSince($0.createdAt) < 120 }
            self?.overlay.show(.message("好，不记这个词", isError: false), autoHide: 1.4)
        }
    }

    // MARK: 刘海岛

    /// 随便问的录音、思考、出错都显示在刘海岛里，不再弹底部悬浮条
    @MainActor private func islandShows(_ s: OverlayModel.State) -> Bool {
        // 已经回到空闲也要收尾，否则取消后会一直停在「在听」
        guard mode == .ask, st.settings.useIsland, state != .idle || island.waiting else { return false }
        switch s {
        case .recording: island.listen(handsFree: overlay.model.handsFree)
        case .processing: island.think()
        case .message(let t, let isError): island.note(t, ok: !isError)
        case .hidden: island.closeSoon()
        case .learned: return false
        }
        return true
    }

    // MARK: 提醒排队

    /// 学到新词、写入日程这类提醒不打断说话：正在录音或处理时先排队，空下来再依次弹出，不会丢
    private var notices: [(state: OverlayModel.State, seconds: Double)] = []

    private func notify(_ s: OverlayModel.State, seconds: Double) {
        notices.append((s, seconds))
        if notices.count > 4 { notices.removeFirst() }
        showNextNotice()
    }

    private func showNextNotice() {
        guard !notices.isEmpty else { return }
        guard state == .idle, overlay.model.state == .hidden else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in self?.showNextNotice() }
            return
        }
        let n = notices.removeFirst()
        overlay.show(n.state, autoHide: n.seconds)
        showNextNotice()
    }

    private func handle(_ a: HotkeyManager.Action) {
        if state == .processing, queued != nil {
            switch a {
            case .switchMode(let m): queued?.mode = m; return
            case .handsFree: queued?.handsFree = true; return
            case .finish: queued = nil; return
            case .cancel(let silent): queued = nil; if silent { return }
            default: break
            }
        }
        switch a {
        case .start(let m): start(m)
        case .switchMode(let m):
            guard state == .recording else { return }
            if m == .ask { overlay.show(.hidden) }   // 先收起听写的悬浮条，换刘海岛上场
            mode = m
            overlay.model.mode = m
            if m == .ask { overlay.show(.recording) }
            if m != .dictate {
                stopLiveStreaming()
        activeCommitTask?.cancel()
        activeCommitTask = nil
            }
            if m == .ask { selectionTask = Task { await TextIO.selectedText() } }
        case .handsFree:
            if state == .recording {
                overlay.model.handsFree = true
                if mode == .ask { overlay.show(.recording) }
            }
        case .finish: finish(fromKeys: true)
        case .cancel(let silent): cancel(silent: silent, fromKeys: true)
        case .pasteLast: pasteLast()
        }
    }

    func start(_ m: Mode) {
        if state == .processing { queued = (m, false); return }
        guard state == .idle else { finish(); return }   // 已经在录：按一下就当结束，不会卡住
        // 开始新录音前，先收尾上一次的纠正监听
        CorrectionMonitor.shared.finalizeNow()
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            AVCaptureDevice.requestAccess(for: .audio) { _ in }
            hotkeys.reset()
            overlay.show(.message("需要麦克风权限", isError: true), autoHide: 2.5)
            return
        }
        // 先取消任何残留的延迟静音/结束音效任务并解除静音，保证每次按 Fn 的变形音 100% 响亮
        muteWork?.cancel()
        muteWork = nil
        stopSoundWork?.cancel()
        stopSoundWork = nil
        AudioDevices.unmuteOutput()
        Sounds.start()

        mode = m
        targetApp = NSWorkspace.shared.frontmostApplication
        app = TextIO.frontAppName
        inputContext = InputContext(appName: app)
        selectionTask = m == .ask ? Task { await TextIO.selectedText() } : nil
        answerCard.close()
        recorder.start(micUID: st.settings.micUID, voiceIsolation: st.settings.voiceIsolation) { [weak self] msg in
            guard let self, self.state == .recording else { return }
            self.cancel(silent: true)
            self.overlay.show(.message(msg, isError: true), autoHide: 2.5)
        }
        // 读当前窗口要等别的软件回话，放到后台，不耽误开始录音
        round += 1
        if st.settings.useContextAwareness {
            let r = round
            Task.detached(priority: .userInitiated) {
                let c = TextIO.captureInputContext()
                await MainActor.run { [weak self] in if let self, self.round == r, self.state == .recording { self.inputContext = c } }
                // 看得见的文字读得慢一些，读完再补上；只在本机挑词用
                let seen = TextIO.visibleText()
                await MainActor.run { [weak self] in if let self, self.round == r, self.state == .recording { self.inputContext.screen = seen } }
            }
        }
        state = .recording
        DeepSeek.prewarm(settings: st.settings)  // 趁说话时先连好，松手后更快出字
        if st.settings.muteBackground {
            // 等 0.42s 机械变形音完整播放完毕再静音背景声音（可被 finish/cancel 精准取消）
            let mw = DispatchWorkItem { [weak self] in
                if self?.state == .recording { AudioDevices.muteOutput() }
            }
            muteWork = mw
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.42, execute: mw)
        }
        overlay.model.mode = m
        overlay.model.handsFree = false
        overlay.model.liveText = ""
        overlay.model.elapsedSeconds = 0
        overlay.model.levels = [CGFloat](repeating: 0.08, count: 14)
        overlay.show(.recording)

        // 边说边出字模式（仅听写 + 本地引擎可用）
        if m == .dictate && st.settings.dictationOutputMode == .liveStreaming && st.settings.asrBackend == .local {
            startLiveStreaming()
        } else {
            stopLiveStreaming()
            activeCommitTask?.cancel()
            activeCommitTask = nil
        }
        beginEarly()
    }

    private func startLiveStreaming() {
        stopLiveStreaming()
        activeCommitTask?.cancel()
        activeCommitTask = nil
        isLiveStreamingActive = true
        chunkStartByte = 0
        hasSpokenInChunk = false
        lastSpeechAt = Date()
        streamedRawParts = []
        streamedOutParts = []

        streamTask = Task { @MainActor [weak self] in
            var lastPreviewAt = Date.distantPast
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 220_000_000)
                guard let self, self.state == .recording, self.isLiveStreamingActive else { break }

                let now = Date()
                let uncommittedSec = Double(max(0, self.recorder.currentByteCount - self.chunkStartByte)) / 32000.0
                let silenceSec = now.timeIntervalSince(self.lastSpeechAt)

                // 1) 句间停顿 >= 0.72s 或单段连续说话 >= 12s：立刻转写整理并直接打进当前输入框
                if self.hasSpokenInChunk && uncommittedSec >= 0.55 && (silenceSec >= 0.72 || uncommittedSec >= 12.0) {
                    let (sliceWAV, endByte, _, _) = self.recorder.snapshotWAV(fromByteOffset: self.chunkStartByte)
                    self.chunkStartByte = endByte
                    self.hasSpokenInChunk = false
                    self.overlay.model.liveText = ""
                    let commit = Task<Void, Never> { @MainActor [weak self] in
                        await self?.commitLiveChunk(wav: sliceWAV)
                    }
                    self.activeCommitTask = commit
                    await commit.value
                    lastPreviewAt = Date()
                    continue
                }

                // 2) 正在说话中：每 ~0.65s 刷新一次底部实时字幕预览
                if self.hasSpokenInChunk && uncommittedSec >= 0.45 && now.timeIntervalSince(lastPreviewAt) >= 0.65 {
                    let expectedStart = self.chunkStartByte
                    let (sliceWAV, _, _, _) = self.recorder.snapshotWAV(fromByteOffset: expectedStart)
                    lastPreviewAt = now
                    if let preview = try? await LocalASR.shared.transcribe(wav: sliceWAV, settings: self.st.settings),
                       !Task.isCancelled,
                       self.state == .recording,
                       self.isLiveStreamingActive,
                       self.chunkStartByte == expectedStart,
                       !preview.isEmpty {
                        self.overlay.model.liveText = preview
                    }
                }
            }
        }
    }

    // MARK: 边说边识别

    /// 说话中途每遇到停顿，就把前面那截先识别掉，松手时只剩最后一小段。切分长度和整段识别时一样，不影响准确率
    struct Early { var parts: [Task<LocalASR.Heard?, Never>]; var tail: Data; var tailHasSpeech: Bool }
    private var earlyTask: Task<Void, Never>?
    private var earlyParts: [Task<LocalASR.Heard?, Never>] = []
    private var earlyStart = 0

    private func beginEarly() {
        earlyTask?.cancel()
        earlyParts = []
        earlyStart = 0
        let s = st.settings
        // 声纹过滤要看整段，不拆
        guard s.asrBackend == .local, !s.voiceprintEnabled, !isLiveStreamingActive else { return }
        earlyTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard let self, !Task.isCancelled, self.state == .recording else { break }
                guard let cut = self.recorder.pauseCut(after: self.earlyStart, minSeconds: 20) else { continue }
                let piece = self.recorder.snapshotWAV(fromByteOffset: self.earlyStart, to: cut)
                self.earlyStart = cut
                guard piece.hasSpeech else { continue }
                let screen = self.inputContext.screen
                self.earlyParts.append(Task { try? await LocalASR.shared.listen(wav: piece.wav, settings: s, screen: screen) })
            }
        }
    }

    /// 在 recorder.stop() 之前调用，取走最后一截
    private func endEarly() -> Early? {
        earlyTask?.cancel()
        earlyTask = nil
        defer { earlyParts = [] }
        guard !earlyParts.isEmpty else { return nil }
        let t = recorder.snapshotWAV(fromByteOffset: earlyStart)
        return Early(parts: earlyParts, tail: t.wav, tailHasSpeech: t.hasSpeech && t.duration >= 0.3)
    }

    private func hear(_ early: Early?, wav: Data, fileURL: URL, settings s: Settings, screen: String) async throws -> LocalASR.Heard {
        if let early {
            var all = LocalASR.Heard(text: "")
            var ok = true
            for p in early.parts {
                guard let h = await p.value else { ok = false; break }
                // 停顿处模型总爱加句号，其实话还没说完；换成逗号，断句交给整理
                all.text += h.text.replacingOccurrences(of: "[。.]$", with: ",", options: .regularExpression)
                all.unsure += h.unsure
            }
            if ok, early.tailHasSpeech {
                if let h = try? await ASR.listen(wav: early.tail, settings: s, screen: screen) { all.text += h.text; all.unsure += h.unsure } else { ok = false }
            }
            if ok, !all.text.isEmpty { return all }
        }
        return try await ASR.listen(wav: wav, fileURL: fileURL, settings: s, screen: screen)
    }

    private func stopLiveStreaming() {
        streamTask?.cancel()
        streamTask = nil
        isLiveStreamingActive = false
        overlay.model.liveText = ""
    }

    @MainActor
    private func commitLiveChunk(wav: Data) async {
        let s = st.settings
        guard let raw = try? await LocalASR.shared.transcribe(wav: wav, settings: s),
              !raw.isEmpty else { return }
        let outText: String
        if s.polish && !s.deepseekKey.isEmpty {
            // 流式单句关闭多要点列表标题，保持自然流畅的即时上屏体验
            var chunkSettings = s
            chunkSettings.autoFormat = false
            if let out = try? await Controller.produce(
                raw: raw,
                mode: .dictate,
                app: app,
                context: s.useContextAwareness ? inputContext : nil,
                selection: "",
                settings: chunkSettings,
                words: st.dictionary,
                snippets: st.snippets,
                facts: st.personalFacts,
                style: st.styleProfile
            ), out.kind == .insert, !out.text.isEmpty {
                outText = out.text
            } else {
                outText = raw
            }
        } else {
            outText = raw
        }
        streamedRawParts.append(raw)
        streamedOutParts.append(outText)
        let stitched = TextIO.smartStitch(outText, beforeCursor: inputContext.beforeCursor, afterCursor: inputContext.afterCursor)
        // 把已上屏的片段更新进光标前上下文，便于下一句衔接
        inputContext.beforeCursor = String((inputContext.beforeCursor + stitched).suffix(240))
        TextIO.insert(stitched, targetApp: targetApp)
    }

    /// fromKeys：按键那边已经自己归位，这时再归位会把用户紧接着按的下一次冲掉
    func finish(fromKeys: Bool = false) {
        guard state == .recording else { return }
        if !fromKeys { hotkeys.reset() }
        muteWork?.cancel()
        muteWork = nil
        let wasStreaming = isLiveStreamingActive
        let tailSnap = wasStreaming ? recorder.snapshotWAV(fromByteOffset: chunkStartByte) : nil
        let hadTailSpeech = hasSpokenInChunk
        stopLiveStreaming()

        let early = endEarly()
        let (wav, dur, hasSpeech) = recorder.stop()
        AudioDevices.unmuteOutput()
        guard dur >= 0.4 else {
            state = .idle
            overlay.show(.hidden)
            return
        }
        if !hasSpeech && !wasStreaming {
            state = .idle
            overlay.show(.hidden)
            return
        }
        let sw = DispatchWorkItem { Sounds.stop() }
        stopSoundWork = sw
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: sw)
        let file = "\(Int(Date().timeIntervalSince1970 * 1000)).wav"
        let fileURL = st.recordingsDir.appendingPathComponent(file)
        try? wav.write(to: fileURL)

        if wasStreaming {
            state = .processing
            overlay.show(.processing)
            let (a, target, ctx) = (app, targetApp, inputContext)
            let inFlightCommit = activeCommitTask
            activeCommitTask = nil
            work = Task { @MainActor [weak self] in
                await inFlightCommit?.value
                guard let self else { return }
                await self.finishLiveStreaming(
                    tailWAV: tailSnap?.wav ?? Data(),
                    tailDuration: tailSnap?.duration ?? 0,
                    hadTailSpeech: hadTailSpeech,
                    fullWAV: wav,
                    fullDuration: dur,
                    file: file,
                    app: a,
                    targetApp: target,
                    context: ctx,
                    existingRaw: self.streamedRawParts,
                    existingOut: self.streamedOutParts
                )
            }
            return
        }

        state = .processing
        overlay.show(.processing)
        let (m, a, target, ctx, sel) = (mode, app, targetApp, inputContext, selectionTask)
        work = Task { @MainActor [weak self] in
            await self?.process(early: early, wav: wav, fileURL: fileURL, duration: dur, file: file, mode: m, app: a, targetApp: target, context: ctx, selection: sel)
        }
    }

    @MainActor
    private func finishLiveStreaming(
        tailWAV: Data,
        tailDuration: Double,
        hadTailSpeech: Bool,
        fullWAV: Data,
        fullDuration: Double,
        file: String,
        app: String,
        targetApp: NSRunningApplication?,
        context: InputContext,
        existingRaw: [String],
        existingOut: [String]
    ) async {
        let s = st.settings
        var allRaw = existingRaw
        var allOut = existingOut
        var lastInserted = ""
        let beforeSnap = TextIO.focusedTextSnapshot()

        // 把最后还没上屏的尾段（或整段，如果期间一直没停顿）转写并上屏
        let shouldProcessTail = (hadTailSpeech && tailDuration >= 0.35) || allOut.isEmpty
        if shouldProcessTail {
            let wavToUse = allOut.isEmpty ? fullWAV : tailWAV
            if let raw = try? await LocalASR.shared.transcribe(wav: wavToUse, settings: s), !raw.isEmpty {
                var chunkSettings = s
                if !allOut.isEmpty { chunkSettings.autoFormat = false }
                let outText: String
                if let out = try? await Controller.produce(
                    raw: raw,
                    mode: .dictate,
                    app: app,
                    context: s.useContextAwareness ? context : nil,
                    selection: "",
                    settings: chunkSettings,
                    words: st.dictionary,
                    snippets: st.snippets,
                    facts: st.personalFacts,
                    style: st.styleProfile
                ), out.kind == .insert, !out.text.isEmpty {
                    outText = out.text
                } else {
                    outText = raw
                }
                let stitched = TextIO.smartStitch(outText, beforeCursor: context.beforeCursor, afterCursor: context.afterCursor)
                allRaw.append(raw)
                allOut.append(stitched)
                lastInserted = stitched
                overlay.show(.hidden)
                TextIO.insert(stitched, targetApp: targetApp, beforeSnapshot: beforeSnap)
            } else {
                overlay.show(.hidden)
            }
        } else {
            overlay.show(.hidden)
        }

        state = .idle
        let combinedRaw = allRaw.joined()
        let combinedOut = allOut.joined()
        if !combinedOut.isEmpty {
            let item = HistoryItem(mode: .dictate, raw: combinedRaw, text: combinedOut, app: app, duration: fullDuration, audioFile: file)
            st.addHistory(item)
            MemoryAssistant.shared.analyzeInBackground(raw: combinedRaw, polished: combinedOut, app: app)
            if !lastInserted.isEmpty {
                CorrectionMonitor.shared.trackInsertion(
                    historyId: item.id,
                    app: app,
                    raw: combinedRaw,
                    insertedText: lastInserted,
                    beforeSnapshot: beforeSnap
                )
            }
        } else {
            try? FileManager.default.removeItem(at: st.recordingsDir.appendingPathComponent(file))
        }
    }

    func cancel(silent: Bool, fromKeys: Bool = false) {
        if !fromKeys { hotkeys.reset() }
        muteWork?.cancel()
        muteWork = nil
        stopSoundWork?.cancel()
        stopSoundWork = nil
        stopLiveStreaming()
        activeCommitTask?.cancel()
        activeCommitTask = nil
        switch state {
        case .idle: return
        case .recording:
            earlyTask?.cancel()
            earlyParts.forEach { $0.cancel() }
            earlyParts = []
            _ = recorder.stop()
            AudioDevices.unmuteOutput()
        case .processing:
            work?.cancel()
        }
        state = .idle
        if silent {
            overlay.show(.hidden)
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.10) { Sounds.cancel() }
            overlay.show(.message("已取消", isError: false), autoHide: 1.0)
        }
    }

    func pasteLast() {
        let text = st.lastTranscript.isEmpty ? (st.history.first?.text ?? "") : st.lastTranscript
        guard !text.isEmpty else {
            overlay.show(.message("还没有可粘贴的内容", isError: true), autoHide: 1.5)
            return
        }
        TextIO.insert(text)
    }

    @MainActor
    private func process(early: Early?, wav: Data, fileURL: URL, duration: Double, file: String, mode: Mode, app: String, targetApp: NSRunningApplication?, context: InputContext, selection: Task<String, Never>?) async {
        let s = st.settings
        func fail(_ msg: String) {
            state = .idle
            Sounds.error()
            overlay.show(.message(msg, isError: true), autoHide: 4)
        }
        do {
            let heard = try await hear(early, wav: wav, fileURL: fileURL, settings: s, screen: context.screen)
            var raw = heard.text
            if Task.isCancelled { return }
            guard !raw.isEmpty else {
                try? FileManager.default.removeItem(at: fileURL)
                if s.asrBackend == .local && s.voiceprintEnabled && LocalASR.shared.lastDroppedBystanderSegments > 0 {
                    fail("已过滤旁人语音，未检测到你的声音")
                } else {
                    fail("没听清，再说一次")
                }
                return
            }
            // 句尾单独说「按回车」：打完字顺手按一下回车
            var pressReturn = false
            if mode == .dictate, let body = VoiceCommand.trailingReturn(raw) {
                pressReturn = true
                raw = body
                if raw.isEmpty {
                    state = .idle
                    overlay.show(.hidden)
                    try? FileManager.default.removeItem(at: fileURL)
                    TextIO.pressReturn()
                    return
                }
            }
            let selText = await selection?.value ?? ""
            let clipText = (mode == .ask && selText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                ? TextIO.safeClipboardContext()
                : ""
            let out = try await Controller.produce(
                raw: raw,
                mode: mode,
                app: app,
                context: s.useContextAwareness ? context : nil,
                selection: selText,
                clipboard: clipText,
                settings: s,
                words: st.dictionary,
                snippets: st.snippets,
                facts: st.personalFacts,
                style: st.styleProfile,
                unsure: heard.unsure
            )
            if Task.isCancelled { return }
            state = .idle
            if out.kind == .cancelled {
                try? FileManager.default.removeItem(at: fileURL)
                overlay.show(.message("已撤回整句", isError: false), autoHide: 1.5)
                return
            }
            let finalText = (mode == .dictate && out.kind == .insert && s.useContextAwareness)
                ? TextIO.smartStitch(out.text, beforeCursor: context.beforeCursor, afterCursor: context.afterCursor)
                : out.text
            var historyItem = HistoryItem(mode: mode, raw: raw, text: finalText, app: app, duration: duration, audioFile: file)
            let onIsland = mode == .ask && s.useIsland
            switch out.kind {
            case .action:
                overlay.show(.hidden)
                if onIsland { island.think() }
                for (i, a) in out.actions.enumerated() {
                    let r = await DesktopActions.run(a)
                    historyItem.text = historyItem.text.isEmpty ? r.text : historyItem.text + "；" + r.text
                    if onIsland {
                        if r.dancing, let now = await Music.card() { island.music(now) } else { island.note(r.text, ok: r.ok) }
                    } else { overlay.show(.message(r.text, isError: !r.ok), autoHide: 3) }
                    if i < out.actions.count - 1 { try? await Task.sleep(nanoseconds: 900_000_000) }
                }
            case .insert:
                if onIsland { island.note(selText.isEmpty ? "写好了" : "改好了", ok: true) }
                // 先收起悬浮条，再采集快照并粘贴（防止悬浮条或系统表情框干扰目标应用焦点）
                overlay.show(out.warning.map { .message($0, isError: true) } ?? .hidden, autoHide: 3)
                let beforeSnap = TextIO.focusedTextSnapshot()
                TextIO.insert(finalText, targetApp: targetApp, beforeSnapshot: beforeSnap) { [weak self] notice in
                    DispatchQueue.main.async {
                        guard let self, self.state == .idle else { return }
                        self.overlay.show(.message(notice, isError: false), autoHide: 3)
                    }
                }
                if pressReturn {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { TextIO.pressReturn() }
                } else if mode == .dictate || mode == .ask {
                    CorrectionMonitor.shared.trackInsertion(
                        historyId: historyItem.id,
                        app: app,
                        raw: raw,
                        insertedText: finalText,
                        beforeSnapshot: beforeSnap
                    )
                }
            case .answer:
                overlay.show(.hidden)
                if onIsland { island.answer(question: raw, finalText, target: targetApp) } else { answerCard.show(question: raw, answer: finalText) }
            case .search:
                overlay.show(.hidden)
                if onIsland { island.note("帮你搜「\(finalText)」", ok: true) }
                var c = URLComponents(string: "https://www.google.com/search")!
                c.queryItems = [URLQueryItem(name: "q", value: finalText)]
                if let u = c.url { NSWorkspace.shared.open(u) }
            case .cancelled:
                break
            }
            st.addHistory(historyItem)
            if mode == .dictate {
                MemoryAssistant.shared.analyzeInBackground(raw: raw, polished: finalText, app: app)
            }
        } catch {
            if Task.isCancelled { return }
            // 转写或处理失败：录音留着，历史里可以重试
            st.addHistory(HistoryItem(mode: mode, raw: "", text: "", app: app, duration: duration, audioFile: file))
            fail(error.localizedDescription)
        }
    }

    struct Output {
        enum Kind { case insert, answer, search, cancelled, action }
        var kind: Kind
        var text: String
        var warning: String?
        var actions: [DeskAction] = []
    }

    /// 转写原文 → 最终输出。历史记录的「重试」也走这里
    static func produce(
        raw: String,
        mode: Mode,
        app: String,
        context: InputContext? = nil,
        selection: String,
        clipboard: String = "",
        settings s: Settings,
        words: [DictWord],
        snippets: [VoiceSnippet] = [],
        facts: [PersonalFact] = [],
        style: StyleProfile,
        unsure: [HabitWords.Hint] = []
    ) async throws -> Output {
        switch mode {
        case .dictate:
            // 0ms 精确匹配语音快捷短语（跳过 LLM 延迟直接展开）
            if let expanded = SnippetMatcher.exactMatch(raw: raw, snippets: snippets) {
                return Output(kind: .insert, text: expanded)
            }
            let latin = HabitWords.latin(HabitStore.shared.counts)
            if s.polish, unsure.isEmpty, let quick = VoiceCommand.quickText(raw, words: words) {
                return Output(kind: .insert, text: quick)
            }
            guard s.polish, !s.deepseekKey.isEmpty else {
                let fallback = SnippetMatcher.inlineExpand(raw, snippets: snippets)
                return Output(kind: .insert, text: fallback, warning: s.polish ? "没填 DeepSeek key，输出的是未整理的原文" : nil)
            }
            let near = SoundMatch.relevant(words, to: raw)
            do {
                let t = try await DeepSeek.chat(
                    system: Prompts.dictate(
                        app: app,
                        context: context,
                        words: near,
                        occupation: s.occupation,
                        terms: s.occupationTerms,
                        snippets: snippets,
                        facts: facts,
                        style: style,
                        styleEnabled: s.autoLearnStyle,
                        autoFormat: s.autoFormat,
                        hints: unsure,
                        latin: latin
                    ),
                    user: "<transcript>\n\(raw)\n</transcript>",
                    fast: true,
                    settings: s
                )
                if t == Prompts.cancelSentinel || t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return Output(kind: .cancelled, text: "")
                }
                // 快捷短语展开后的内容不参与比对，否则会被当成 AI 自己加的
                let checked = snippets.contains { !$0.expansion.isEmpty && t.contains($0.expansion) } ? t
                    : EditGuard.check(raw: raw, out: t, licensed: near.map(\.word) + s.occupationTerms + latin + unsure.map(\.word), seen: [context?.windowTitle, context?.beforeCursor, context?.afterCursor, context?.screen].compactMap { $0 }.joined(separator: " ")).text
                let finalOut = SnippetMatcher.inlineExpand(checked, snippets: snippets)
                // 整理结果比原文长出一大截（且不含快捷短语展开），多半是模型在答题而不是整理，退回原文
                let maxAllowed = raw.count * 3 + 60 + SnippetMatcher.expandedLength(in: finalOut, snippets: snippets)
                if finalOut.count > maxAllowed { return Output(kind: .insert, text: raw) }
                return Output(kind: .insert, text: finalOut)
            } catch {
                return Output(kind: .insert, text: SnippetMatcher.inlineExpand(raw, snippets: snippets), warning: "整理失败，输出的是原文")
            }
        case .translate:
            let t = try await DeepSeek.chat(
                system: Prompts.translate(target: s.translateTarget, words: SoundMatch.relevant(words, to: raw), occupation: s.occupation, terms: s.occupationTerms),
                user: "<transcript>\n\(raw)\n</transcript>",
                fast: true,
                settings: s
            )
            return Output(kind: .insert, text: t)
        case .ask:
            if let a = DeskAction.quick(raw) { return Output(kind: .action, text: "", actions: [a]) }
            // 同时问两件事：是不是要操作电脑（很快）、正常该怎么回答。是操作就不用等后者
            async let full = answer(raw: raw, app: app, context: context, selection: selection, clipboard: clipboard, settings: s, facts: facts, style: style)
            let reply = try? await DeepSeek.chat(system: DeskAction.prompt, user: "<voice>\n\(raw)\n</voice>", json: true, fast: true, settings: s)
            if let o = jsonObject(reply ?? ""), let list = o["actions"] as? [[String: Any]] {
                let acts = list.compactMap(DeskAction.init(json:)).prefix(4)
                if !acts.isEmpty { return Output(kind: .action, text: "", actions: Array(acts)) }
            }
            return try await full
        }
    }

    private static func jsonObject(_ reply: String) -> [String: Any]? {
        guard let a = reply.firstIndex(of: "{"), let b = reply.lastIndex(of: "}"), a < b else { return nil }
        return (try? JSONSerialization.jsonObject(with: Data(reply[a...b].utf8))) as? [String: Any]
    }

    private static func answer(raw: String, app: String, context: InputContext?, selection: String, clipboard: String, settings s: Settings, facts: [PersonalFact], style: StyleProfile) async throws -> Output {
            let hasSel = !selection.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let sys = hasSel
                ? Prompts.askWithSelection(app: app)
                : Prompts.askWithoutSelection(app: app, context: context, facts: facts, clipboard: clipboard, style: style, styleEnabled: s.autoLearnStyle)
            let user = hasSel ? "<selection>\n\(selection)\n</selection>\n<voice>\n\(raw)\n</voice>" : "<voice>\n\(raw)\n</voice>"
            let reply = try await DeepSeek.chat(system: sys, user: user, json: true, settings: s)
            var body = reply
            if let a = body.firstIndex(of: "{"), let b = body.lastIndex(of: "}"), a < b { body = String(body[a...b]) }
            guard let obj = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any],
                  let content = obj["content"] as? String else {
                // 回答里带了没转义的引号，JSON 就解析不了：直接把正文取出来，别把代码显示给用户
                if let k = body.range(of: #""content"\s*:\s*""#, options: .regularExpression), let e = body.range(of: #""\s*\}\s*$"#, options: .regularExpression), k.upperBound <= e.lowerBound {
                    let c = body[k.upperBound..<e.lowerBound].replacingOccurrences(of: "\\n", with: "\n").replacingOccurrences(of: "\\\"", with: "\"")
                    let write = body[..<k.lowerBound].range(of: #""type"\s*:\s*"(write|edit)""#, options: .regularExpression) != nil
                    return Output(kind: write ? .insert : .answer, text: c)
                }
                return Output(kind: .answer, text: reply)
            }
            switch obj["type"] as? String {
            case "edit", "write": return Output(kind: .insert, text: content)
            case "search": return Output(kind: .search, text: content)
            default: return Output(kind: .answer, text: content)
            }
    }
}
