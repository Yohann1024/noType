import Foundation
import UIKit

/// 统筹 iOS 主应用与键盘扩展的语音听写全流程：录音 → 转写 → DeepSeek Flash 整理/翻译/问答 → 写入剪贴板/App Group → 后台同步日历与提醒
@MainActor
final class DictationCoordinator: ObservableObject {
    static let shared = DictationCoordinator()

    enum Phase: Equatable { case idle, recording, processing }

    @Published var phase: Phase = .idle
    @Published var mode: InputMode = .dictate
    @Published var liveText: String = ""
    @Published var lastOutput: String = ""
    @Published var askAnswer: String? = nil
    @Published var toastMessage: String? = nil
    @Published var levels: [CGFloat] = Array(repeating: 0.08, count: 16)
    @Published var isKeyboardArmed: Bool = false

    let speech = SpeechEngine()
    private var st: AppStore { AppStore.shared }
    private var darwinObservers: [DarwinObserver] = []
    private var triggeredFromKeyboard = false
    private var selectedText = ""        // 键盘里选中的文字，有值就是「说话修改」
    private var toastTask: Task<Void, Never>?
    private var processTask: Task<Void, Never>?

    private init() {
        speech.onLevel = { [weak self] lv in
            guard let self, self.phase == .recording else { return }
            let boosted = lv < 0.03 ? (lv * 18.0) : (lv * 10.0)
            let v = min(1.0, max(0.08, CGFloat(boosted)))
            self.levels.removeFirst()
            self.levels.append(v)
            if self.triggeredFromKeyboard {
                SharedBridge.updateState(notify: false) { $0.level = Float(v) }
            }
        }
        speech.onPartialText = { [weak self] text in
            guard let self, self.phase == .recording else { return }
            self.liveText = text
            if self.triggeredFromKeyboard || self.st.settings.outputMode == .liveStreaming {
                SharedBridge.updateState {
                    $0.phase = .recording
                    $0.liveText = text
                }
            }
        }
        MemoryService.shared.onActionToast = { [weak self] msg in
            self?.showToast(msg)
        }
        setupKeyboardIPC()
    }

    private func setupKeyboardIPC() {
        darwinObservers = [
            SharedBridge.observeDarwin(SharedBridge.cmdStartRecording) { [weak self] in
                guard let self else { return }
                let b = SharedBridge.readState()
                let m = InputMode(rawValue: b.mode) ?? .dictate
                self.start(mode: m, fromKeyboard: true)
            },
            SharedBridge.observeDarwin(SharedBridge.cmdStopRecording) { [weak self] in
                self?.finish()
            },
            SharedBridge.observeDarwin(SharedBridge.cmdCancelRecording) { [weak self] in
                self?.cancel()
            },
            SharedBridge.observeDarwin(SharedBridge.cmdCorrection) {
                Task { await IOSLearningEngine.shared.consumeKeyboardCorrection() }
            },
        ]
    }

    func showToast(_ msg: String, duration: Double = 3.0) {
        toastTask?.cancel()
        toastMessage = msg
        toastTask = Task {
            try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
            if !Task.isCancelled { toastMessage = nil }
        }
    }

    func armForKeyboard(silent: Bool = false) {
        Task {
            let perms = await SpeechEngine.requestPermissions()
            guard perms.mic else {
                if !silent { showToast("请先在系统设置里开启麦克风权限") }
                return
            }
            do {
                try speech.armBackgroundSession()
                isKeyboardArmed = true
                if !silent { showToast("可以了，切回刚才的应用直接说") }
            } catch {
                if !silent { showToast("激活后台语音失败：\(error.localizedDescription)") }
            }
        }
    }

    func disarmForKeyboard() {
        speech.disarmBackgroundSession()
        isKeyboardArmed = false
    }

    /// useBridge：这次录音由键盘发起（含键盘跳转到主应用的情况），目标语言和选中文字从共享状态里取
    func start(mode m: InputMode? = nil, fromKeyboard: Bool = false, useBridge: Bool = false) {
        guard phase == .idle else { return }
        if let m { mode = m }
        triggeredFromKeyboard = fromKeyboard
        selectedText = ""
        if fromKeyboard || useBridge {
            let b = SharedBridge.readState()
            if mode == .translate, !b.target.isEmpty { st.settings.translateTarget = b.target }
            if mode == .ask { selectedText = b.selection }
        }

        Task {
            if !SpeechEngine.micAuthorized || (st.settings.asrBackend == .appleOnDevice && !SpeechEngine.speechAuthorized) {
                let perms = await SpeechEngine.requestPermissions()
                guard perms.mic else {
                    showToast("需要麦克风权限")
                    updateBridgeError("需要麦克风权限")
                    return
                }
                if st.settings.asrBackend == .appleOnDevice && !perms.speech {
                    showToast("需要语音识别权限")
                    updateBridgeError("需要语音识别权限")
                    return
                }
            }

            liveText = ""
            askAnswer = nil
            levels = Array(repeating: 0.08, count: 16)
            Feedback.start()

            do {
                try speech.startRecording(
                    language: st.settings.language,
                    useAppleASR: st.settings.asrBackend == .appleOnDevice,
                    hints: hintWords
                )
                phase = .recording
                DeepSeekClient.prewarm(settings: st.settings)
                SharedBridge.updateState {
                    $0.phase = .recording
                    $0.mode = self.mode.rawValue
                    $0.liveText = ""
                    $0.statusMessage = ""
                }
            } catch {
                showToast(error.localizedDescription)
                updateBridgeError(error.localizedDescription)
            }
        }
    }

    func finish() {
        guard phase == .recording else { return }
        Feedback.stop()
        phase = .processing
        SharedBridge.updateState {
            $0.phase = .processing
            $0.statusMessage = "整理中…"
        }

        let currentMode = mode
        let fromKB = triggeredFromKeyboard

        processTask = Task {
            let (appleRaw, wav, dur) = await speech.stopRecording()
            guard dur >= 0.35 else {
                phase = .idle
                SharedBridge.updateState { $0.phase = .idle; $0.liveText = "" }
                return
            }

            let s = st.settings
            do {
                let raw: String
                if s.asrBackend == .cohereCloud {
                    raw = try await CohereCloudASR.transcribe(wav: wav, settings: s)
                } else {
                    raw = appleRaw
                }

                guard !raw.isEmpty else {
                    phase = .idle
                    showToast("没听清，再说一次")
                    updateBridgeError("没听清，再说一次")
                    return
                }

                let finalResult = try await produce(raw: raw, mode: currentMode, settings: s)
                if Task.isCancelled { return }
                phase = .idle
                liveText = ""
                if finalResult.cancelled {
                    showToast("已撤回整句")
                    SharedBridge.updateState {
                        $0.phase = .idle
                        $0.liveText = ""
                        $0.statusMessage = "已撤回整句"
                    }
                    return
                }
                lastOutput = finalResult.text
                let item = HistoryItem(mode: currentMode, raw: raw, text: finalResult.text, duration: dur)

                if finalResult.isAnswerCard && !fromKB {
                    askAnswer = finalResult.text
                } else {
                    UIPasteboard.general.string = finalResult.text
                    SharedBridge.updateState {
                        $0.phase = .done
                        $0.liveText = ""
                        $0.pendingInsertText = finalResult.text
                        $0.pendingInsertId = item.id.uuidString
                        $0.statusMessage = "已上屏"
                    }
                    if !fromKB {
                        showToast("已整理并复制到剪贴板，切回原应用自动上屏")
                    }
                }

                st.addHistory(item)

                // 引导里试说的那句不当真，别写进日历
                if currentMode == .dictate, st.settings.onboardingDone {
                    MemoryService.shared.analyzeInBackground(utterance: finalResult.text)
                }
            } catch {
                if Task.isCancelled { return }
                phase = .idle
                showToast(error.localizedDescription)
                updateBridgeError(error.localizedDescription)
            }
        }
    }

    func cancel() {
        guard phase != .idle else { return }
        Feedback.cancel()
        if phase == .recording { speech.cancelRecording() }
        processTask?.cancel()
        phase = .idle
        liveText = ""
        SharedBridge.updateState {
            $0.phase = .idle
            $0.liveText = ""
            $0.statusMessage = ""
        }
    }

    private func updateBridgeError(_ msg: String) {
        SharedBridge.updateState {
            $0.phase = .error
            $0.statusMessage = msg
        }
    }

    /// 苹果识别最多吃 100 个提示词：先放学到的词，再放行业词，其余名额给别的词
    private var hintWords: [String] {
        let learned = st.dictionary.filter { $0.autoLearned || !$0.note.isEmpty }.map(\.word)
        let rest = st.dictionary.filter { !$0.autoLearned && $0.note.isEmpty }.map(\.word)
        return Array(learned.prefix(40)) + Array(st.settings.occupationTerms.prefix(25)) + rest
    }

    private func safeClipboardContext() -> String {
        guard UIPasteboard.general.hasStrings, let raw = UIPasteboard.general.string else { return "" }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 10000 else { return "" }
        let lower = trimmed.lowercased()
        let secrets = ["sk-", "ghp_", "gho_", "xoxb-", "aiza", "-----begin ", "eyj"]
        if secrets.contains(where: { lower.hasPrefix($0) || lower.contains("\n" + $0) }) { return "" }
        if !trimmed.contains(where: { $0.isWhitespace }) && trimmed.count >= 32 && trimmed.allSatisfy({ $0.isASCII }) { return "" }
        return String(trimmed.prefix(2400))
    }

    private func produce(raw: String, mode: InputMode, settings s: IOSSettings) async throws -> (text: String, isAnswerCard: Bool, cancelled: Bool) {
        switch mode {
        case .dictate:
            if let expanded = SnippetMatcher.exactMatch(raw: raw, snippets: st.snippets) {
                return (expanded, false, false)
            }
            if s.polish, let quick = VoiceCommand.quickText(raw, words: st.dictionary) { return (quick, false, false) }
            guard s.polish, !s.deepseekKey.isEmpty else {
                return (SnippetMatcher.inlineExpand(raw, snippets: st.snippets), false, false)
            }
            let polished = (try? await DeepSeekClient.chat(
                system: Prompts.dictate(
                    words: SoundMatch.relevant(st.dictionary, to: raw),
                    occupation: s.occupation,
                    terms: s.occupationTerms,
                    snippets: st.snippets,
                    facts: st.personalFacts,
                    style: st.styleProfile,
                    styleEnabled: s.autoLearnStyle,
                    autoFormat: s.autoFormat
                ),
                user: "<transcript>\n\(raw)\n</transcript>",
                fast: true,
                settings: s
            )) ?? raw
            if polished == Prompts.cancelSentinel || polished.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return ("", false, true)
            }
            let expandedOut = SnippetMatcher.inlineExpand(polished, snippets: st.snippets)
            let maxAllowed = raw.count * 3 + 60 + SnippetMatcher.expandedLength(in: expandedOut, snippets: st.snippets)
            if expandedOut.count > maxAllowed { return (raw, false, false) }
            return (expandedOut, false, false)

        case .translate:
            let translated = try await DeepSeekClient.chat(
                system: Prompts.translate(target: s.translateTarget, words: SoundMatch.relevant(st.dictionary, to: raw), occupation: s.occupation, terms: s.occupationTerms),
                user: "<transcript>\n\(raw)\n</transcript>",
                fast: true,
                settings: s
            )
            return (translated, false, false)

        case .ask where !selectedText.isEmpty:
            let edited = try await DeepSeekClient.chat(
                system: Prompts.edit(words: SoundMatch.relevant(st.dictionary, to: raw), occupation: s.occupation, terms: s.occupationTerms),
                user: "<selection>\n\(selectedText)\n</selection>\n<voice>\n\(raw)\n</voice>",
                fast: true,
                settings: s
            )
            return (edited, false, false)

        case .ask:
            let clip = safeClipboardContext()
            let reply = try await DeepSeekClient.chat(
                system: Prompts.ask(facts: st.personalFacts, clipboard: clip, style: st.styleProfile, styleEnabled: s.autoLearnStyle),
                user: "<voice>\n\(raw)\n</voice>",
                json: true,
                settings: s
            )
            if let obj = IOSLearningEngine.parseJSON(reply),
               let content = obj["content"] as? String {
                let isWrite = (obj["type"] as? String) == "write"
                return (content, !isWrite, false)
            }
            return (reply, true, false)
        }
    }
}
