import UIKit
import SwiftUI

@MainActor
final class KeyboardBridgeModel: ObservableObject {
    @Published var bridge = SharedBridge.readState()
    @Published var selectedMode: InputMode = .dictate
    @Published var hasFullAccess: Bool = false
    @Published var needsInputModeSwitchKey: Bool = true
    @Published var recentTexts: [String] = []
    @Published var waveLevels: [CGFloat] = Array(repeating: 0.14, count: 14)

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

        if allowAutoInsert,
           !state.pendingInsertText.isEmpty,
           !state.pendingInsertId.isEmpty,
           state.pendingInsertId != lastInsertedId {
            // 仅自动上屏最近 60 秒内完成的结果，避免旧记录意外上屏
            if Date().timeIntervalSince1970 - state.updatedAt < 60 {
                lastInsertedId = state.pendingInsertId
                onInsertText?(state.pendingInsertText)
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            } else {
                lastInsertedId = state.pendingInsertId
            }
        }
    }

    func tapMic() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        let latest = SharedBridge.readState()
        bridge = latest

        switch latest.phase {
        case .recording:
            SharedBridge.postDarwin(SharedBridge.cmdStopRecording)
        case .processing:
            break
        default:
            if latest.isBackgroundAlive {
                // 后台麦克风会话已就绪：无需切 App，直接触发主应用开始录音
                SharedBridge.updateState(notify: false) {
                    $0.mode = self.selectedMode.rawValue
                    $0.liveText = ""
                    $0.statusMessage = ""
                }
                SharedBridge.postDarwin(SharedBridge.cmdStartRecording)
            } else {
                // 后台会话未激活：一键跳主应用激活后台音频会话并立即录音
                if let url = URL(string: "notype://record?mode=\(selectedMode.rawValue)") {
                    onOpenURL?(url)
                }
            }
        }
    }

    func tapCancel() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        SharedBridge.postDarwin(SharedBridge.cmdCancelRecording)
    }

    func tapArmOnly() {
        if let url = URL(string: "notype://arm") {
            onOpenURL?(url)
        }
    }

    func insert(_ text: String) {
        onInsertText?(text)
    }

    func deleteBackward() {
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

        let hc = view.heightAnchor.constraint(equalToConstant: 242)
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
        model.refresh(allowAutoInsert: true)
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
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
