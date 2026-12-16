import UIKit
import SwiftUI

@MainActor
final class KeyboardBridgeModel: ObservableObject {
    @Published var bridge = SharedBridge.readState()
    @Published var selectedMode: InputMode = .dictate
    @Published var hasFullAccess: Bool = false
    @Published var needsInputModeSwitchKey: Bool = true
    @Published var recentTexts: [String] = []
    @Published var waveLevels: [CGFloat] = Array(repeating: 0.10, count: 7)
    @Published var targets: [String] = ["英语"]
    @Published var selection: String = ""
    @Published var hasText = false
    @Published var returnTitle = "换行"
    @Published var notice = ""
    @Published var canUndo = false
    @Published var learned: LearnedNotice?
    private var learnedObserver: DarwinObserver?
    private struct Watch: Codable { var historyId: UUID; var text: String; var before: String; var after: String; var at: Date }
    private var watch: Watch?

    /// 切换应用后系统会留着旧的键盘实例，它们也会收到通知。
    /// 只有最近被用到的那个才能上屏、播动画，否则结果会被看不见的旧键盘吃掉
    private let instanceID = UUID().uuidString
    func claim() {
        if defaults.string(forKey: "notype.kb.active") != instanceID { defaults.set(instanceID, forKey: "notype.kb.active") }
    }
    private var isCurrent: Bool { defaults.string(forKey: "notype.kb.active") == instanceID }
    private var settle: Task<Void, Never>?
    private var lastInserted = ""
    private var replacedSelection = ""

    var proxyContext: (() -> (before: String, selected: String, after: String))?
    var onCopy: ((String) -> Void)?
    var onInsertText: ((String) -> Void)?
    var onDeleteBackward: (() -> Void)?
    var onNextKeyboard: (() -> Void)?
    var onOpenURL: ((URL) -> Void)?

    private var darwinObserver: DarwinObserver?
    private var pollTimer: Timer?
    private let defaults = UserDefaults(suiteName: SharedBridge.appGroupID) ?? .standard
    private let lastInsertedKey = "notype.kb.lastInsertedId"

    private var lastInsertedId: String {
        get { defaults.string(forKey: lastInsertedKey) ?? "" }
        set { defaults.set(newValue, forKey: lastInsertedKey) }
    }

    init() {
        refresh(allowAutoInsert: false)
        if let d = defaults.data(forKey: "notype.kb.watch") { watch = try? JSONDecoder().decode(Watch.self, from: d) }
        learnedObserver = SharedBridge.observeDarwin(SharedBridge.eventLearned) { [weak self] in
            Task { @MainActor in self?.showLearned() }
        }
        darwinObserver = SharedBridge.observeDarwin(SharedBridge.eventStateChanged) { [weak self] in
            Task { @MainActor in
                self?.refresh(allowAutoInsert: true)
            }
        }
        // 录音时定期刷新电平波形；空闲时每 1s 检查后台心跳是否仍在线
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.16, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let latest = SharedBridge.readState()
                if latest.phase == .recording {
                    self.bridge = latest
                    self.waveLevels.removeFirst()
                    self.waveLevels.append(max(0.10, min(1.0, CGFloat(latest.level))))
                } else if latest != self.bridge {
                    self.refresh(allowAutoInsert: true)
                }
            }
        }
    }

    deinit {
        pollTimer?.invalidate()
        darwinObserver?.stop()
    }

    func refresh(allowAutoInsert: Bool) {
        let state = SharedBridge.readState()
        bridge = state

        AppStore.shared.reloadFromDisk()
        recentTexts = AppStore.shared.history.prefix(4).map { $0.correctedText ?? $0.text }
        let t = AppStore.shared.settings.translateTargets.prefix(3)
        targets = t.isEmpty ? [AppStore.shared.settings.translateTarget] : Array(t)
        if state.phase == .error { flash(state.statusMessage) }

        if allowAutoInsert, isCurrent,
           !state.pendingInsertText.isEmpty,
           !state.pendingInsertId.isEmpty,
           state.pendingInsertId != lastInsertedId {
            // 仅自动上屏最近 60 秒内完成的结果，避免旧记录意外上屏
            if Date().timeIntervalSince1970 - state.updatedAt < 60 {
                lastInsertedId = state.pendingInsertId
                deliver(state)
            } else {
                lastInsertedId = state.pendingInsertId
            }
        }
    }

    /// 成品上屏。说话修改时，如果选中的内容已经变了就只复制，避免插错位置
    private func deliver(_ state: SharedBridge.BridgeState) {
        let original = state.mode == InputMode.ask.rawValue ? state.selection : ""
        if !original.isEmpty, proxyContext?().selected != original {
            onCopy?(state.pendingInsertText)
            flash("选中的内容变了，结果已复制")
            return
        }
        let ctx = proxyContext?()
        onInsertText?(state.pendingInsertText)
        if state.mode == InputMode.dictate.rawValue, let id = UUID(uuidString: state.pendingInsertId) {
            setWatch(Watch(historyId: id, text: state.pendingInsertText, before: String((ctx?.before ?? "").suffix(12)), after: String((ctx?.after ?? "").prefix(12)), at: Date()))
        }
        lastInserted = state.pendingInsertText
        replacedSelection = original
        canUndo = true
        haptic(.light)
    }

    private func setWatch(_ w: Watch?) {
        watch = w
        defaults.set(w.flatMap { try? JSONEncoder().encode($0) }, forKey: "notype.kb.watch")
    }

    /// 输入框有变化时调用。停手 2 秒后，如果刚上屏的那段被改过，就交给主应用学习。
    /// 用别的输入法改完再切回来也算，因为上屏内容记在共享存储里
    func checkCorrection() {
        guard let w = watch else { return }
        guard Date().timeIntervalSince(w.at) < 180 else { setWatch(nil); return }
        settle?.cancel()
        settle = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled, let self, let w = self.watch, let c = self.proxyContext?() else { return }
            let full = c.before + c.selected + c.after
            guard !full.contains(w.text) else { return }
            guard let now = Self.span(in: full, before: w.before, after: w.after) else { return }
            let edited = now.trimmingCharacters(in: .whitespacesAndNewlines)
            // 整段清空（多半是发出去了）或改得面目全非，都不当成纠错
            guard !edited.isEmpty, edited.count * 2 >= w.text.count, edited.count <= w.text.count * 2 + 10 else { return }
            let kept = Set(w.text).intersection(Set(edited)).count
            guard kept * 2 >= Set(w.text).count else { return }
            guard self.isCurrent else { return }
            SharedBridge.put(SharedBridge.Correction(historyId: w.historyId, before: w.text, after: edited), "correction.json")
            SharedBridge.postDarwin(SharedBridge.cmdCorrection)
            self.setWatch(nil)
        }
    }

    private static func span(in full: String, before: String, after: String) -> String? {
        var a = full.startIndex, b = full.endIndex
        if !before.isEmpty { guard let r = full.range(of: before) else { return nil }; a = r.upperBound }
        if !after.isEmpty { guard let r = full.range(of: after, options: .backwards, range: a..<full.endIndex) else { return nil }; b = r.lowerBound }
        return String(full[a..<b])
    }

    func showLearned() {
        guard isCurrent, let n = SharedBridge.take(LearnedNotice.self, "learned.json") else { return }
        haptic(.medium)
        withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { learned = n }
        Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if learned?.id == n.id { withAnimation(.easeOut(duration: 0.25)) { learned = nil } }
        }
    }

    /// 撤销刚上屏的内容：光标前必须还是那段文字才动
    func undo() {
        haptic(.light)
        defer { canUndo = false; lastInserted = ""; replacedSelection = "" }
        let before = proxyContext?().before ?? ""
        let tail = String(before.suffix(12))
        guard !tail.isEmpty, lastInserted.hasSuffix(tail) || tail.hasSuffix(lastInserted) else {
            flash("光标已移动，没法撤销")
            return
        }
        for _ in 0..<lastInserted.count { onDeleteBackward?() }
        if !replacedSelection.isEmpty { onInsertText?(replacedSelection) }
    }

    func flash(_ msg: String) {
        guard !msg.isEmpty, msg != notice else { return }
        notice = msg
        Task {
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            if notice == msg { notice = "" }
        }
    }

    func haptic(_ style: UIImpactFeedbackGenerator.FeedbackStyle) {
        guard AppStore.shared.settings.haptics else { return }
        UIImpactFeedbackGenerator(style: style).impactOccurred()
    }

    func tapMic() {
        let latest = SharedBridge.readState()
        bridge = latest
        switch latest.phase {
        case .recording:
            claim()
            haptic(.medium)
            SharedBridge.postDarwin(SharedBridge.cmdStopRecording)
        case .processing: break
        default: begin(.dictate)
        }
    }

    /// 麦克风只能由主应用在前台唤醒，所以休眠后要跳过去一次
    private func openApp(_ mode: InputMode) {
        guard let url = URL(string: "notype://record?mode=\(mode.rawValue)") else { return }
        notice = "正在打开 noType…"
        onOpenURL?(url)
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if SharedBridge.readState().phase == .idle {
                notice = ""
                flash("没打开，请先手动打开一次 noType")
            } else { notice = "" }
        }
    }

    func begin(_ mode: InputMode, target: String = "") {
        claim()
        haptic(.medium)
        selectedMode = mode
        canUndo = false
        notice = ""
        waveLevels = Array(repeating: 0.10, count: 7)
        let sel = mode == .ask ? (proxyContext?().selected ?? "") : ""
        SharedBridge.updateState(notify: false) {
            $0.mode = mode.rawValue
            $0.target = target
            $0.selection = sel
            $0.liveText = ""
            $0.statusMessage = ""
        }
        if SharedBridge.readState().isBackgroundAlive {
            // 后台麦克风已就绪：不用切应用，直接开始录
            SharedBridge.postDarwin(SharedBridge.cmdStartRecording)
            // 主应用刚好被系统挂起时收不到通知：没开录就改成打开它
            Task {
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                if SharedBridge.readState().phase == .idle { openApp(mode) }
            }
        } else {
            openApp(mode)
        }
    }

    func tapCancel() {
        haptic(.light)
        SharedBridge.postDarwin(SharedBridge.cmdCancelRecording)
        // 主应用已被系统关掉时收不到取消，自己退回待机
        if !SharedBridge.readState().isBackgroundAlive {
            SharedBridge.updateState { $0.phase = .idle }
        }
    }

    func tapArmOnly() {
        if let url = URL(string: "notype://arm") {
            onOpenURL?(url)
        }
    }

    func insert(_ text: String) {
        canUndo = false
        onInsertText?(text)
    }

    func deleteBackward() {
        canUndo = false
        onDeleteBackward?()
    }

    func nextKeyboard() {
        onNextKeyboard?()
    }
}

final class KeyboardViewController: UIInputViewController {
    private let model = KeyboardBridgeModel()
    private var hostingController: UIHostingController<KeyboardView>?
    private var heightConstraint: NSLayoutConstraint?

    override func viewDidLoad() {
        super.viewDidLoad()

        model.hasFullAccess = hasFullAccess
        model.needsInputModeSwitchKey = needsInputModeSwitchKey

        model.onInsertText = { [weak self] text in
            self?.textDocumentProxy.insertText(text)
        }
        model.onDeleteBackward = { [weak self] in
            self?.textDocumentProxy.deleteBackward()
        }
        model.proxyContext = { [weak self] in
            let p = self?.textDocumentProxy
            return (p?.documentContextBeforeInput ?? "", p?.selectedText ?? "", p?.documentContextAfterInput ?? "")
        }
        model.onCopy = { UIPasteboard.general.string = $0 }
        model.onNextKeyboard = { [weak self] in
            self?.advanceToNextInputMode()
        }
        model.onOpenURL = { [weak self] url in
            self?.openHostApp(url: url)
        }

        let host = UIHostingController(rootView: KeyboardView(model: model))
        host.view.translatesAutoresizingMaskIntoConstraints = false
        host.view.backgroundColor = .clear

        addChild(host)
        view.addSubview(host.view)
        host.didMove(toParent: self)

        let hc = view.heightAnchor.constraint(equalToConstant: 268)
        hc.priority = .required
        heightConstraint = hc

        NSLayoutConstraint.activate([
            hc,
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        hostingController = host
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        model.hasFullAccess = hasFullAccess
        model.needsInputModeSwitchKey = needsInputModeSwitchKey
        model.claim()
        fitHeight()
        if hasFullAccess {
            // 告诉主应用键盘已能正常使用（引导页据此打勾）
            UserDefaults(suiteName: SharedBridge.appGroupID)?.set(true, forKey: SharedBridge.fullAccessKey)
        }
        syncContext()
        model.refresh(allowAutoInsert: true)
        model.checkCorrection()
        model.showLearned()
    }

    /// 需要自己画地球键的机型，底部多留一行
    private func fitHeight() { heightConstraint?.constant = needsInputModeSwitchKey ? 312 : 268 }

    private func syncContext() {
        if view.window != nil { model.claim() }
        let p = textDocumentProxy
        model.selection = p.selectedText ?? ""
        model.hasText = p.hasText
        switch p.returnKeyType ?? .default {
        case .send: model.returnTitle = "发送"
        case .search, .google, .yahoo: model.returnTitle = "搜索"
        case .go: model.returnTitle = "前往"
        case .done: model.returnTitle = "完成"
        case .next: model.returnTitle = "下一项"
        case .join: model.returnTitle = "加入"
        default: model.returnTitle = "换行"
        }
    }

    override func selectionDidChange(_ textInput: UITextInput?) {
        super.selectionDidChange(textInput)
        syncContext()
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        syncContext()
        model.checkCorrection()
        model.needsInputModeSwitchKey = needsInputModeSwitchKey
    }

    /// 通过 Responder Chain 调用宿主 UIApplication 打开 notype:// 深度链接
    private func openHostApp(url: URL) {
        var responder: UIResponder? = self
        while let r = responder {
            if let app = r as? UIApplication {
                app.open(url, options: [:], completionHandler: nil)
                return
            }
            responder = r.next
        }
    }
}
