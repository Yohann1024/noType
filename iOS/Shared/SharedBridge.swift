import Foundation

/// 主应用 `noType` 与键盘扩展 `noTypeKeyboard` 之间的共享存储与 Darwin 跨进程通信桥。
enum SharedBridge {
    static let appGroupID = "group.com.clay.notype"

    // Darwin 跨进程通知名
    static let cmdStartRecording = "com.clay.notype.cmd.start"
    static let cmdStopRecording = "com.clay.notype.cmd.stop"
    static let cmdCancelRecording = "com.clay.notype.cmd.cancel"
    static let eventStateChanged = "com.clay.notype.event.state"

    struct BridgeState: Codable, Equatable {
        enum Phase: String, Codable { case idle, recording, processing, done, error }
        var phase: Phase = .idle
        var sessionArmed: Bool = false        // 主应用是否正持有后台麦克风会话
        var armedHeartbeat: TimeInterval = 0  // 心跳时间戳（判断后台会话是否存活）
        var mode: String = "dictate"
        var liveText: String = ""             // 边说边出字实时字幕
        var pendingInsertText: String = ""    // 待键盘上屏的最终成品文字
        var pendingInsertId: String = ""      // 去重 ID，防止键盘重复插入同一条
        var statusMessage: String = ""        // 状态或提示（如「已写入日历…」「已自动加入词典…」）
        var level: Float = 0.08
        var updatedAt: TimeInterval = 0

        var isBackgroundAlive: Bool {
            sessionArmed && (Date().timeIntervalSince1970 - armedHeartbeat) < 12.0
        }
    }

    static var containerURL: URL {
        if let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) {
            return url
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("noType", isDirectory: true)
    }

    static var dataDir: URL {
        let dir = containerURL.appendingPathComponent("Data", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static var bridgeFileURL: URL {
        dataDir.appendingPathComponent("bridge_state.json")
    }

    static func readState() -> BridgeState {
        guard let data = try? Data(contentsOf: bridgeFileURL),
              let state = try? JSONDecoder().decode(BridgeState.self, from: data) else {
            return BridgeState()
        }
        return state
    }

    static func writeState(_ state: BridgeState, notify: Bool = true) {
        var s = state
        s.updatedAt = Date().timeIntervalSince1970
        guard let data = try? JSONEncoder().encode(s) else { return }
        try? data.write(to: bridgeFileURL, options: .atomic)
        if notify { postDarwin(eventStateChanged) }
    }

    static func updateState(notify: Bool = true, _ mutate: (inout BridgeState) -> Void) {
        var s = readState()
        mutate(&s)
        writeState(s, notify: notify)
    }

    static func postDarwin(_ name: String) {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterPostNotification(center, CFNotificationName(name as CFString), nil, nil, true)
    }

    /// 注册 Darwin 跨进程通知监听（返回用于移除的 observer token）
    static func observeDarwin(_ name: String, handler: @escaping () -> Void) -> DarwinObserver {
        DarwinObserver(name: name, handler: handler)
    }
}

final class DarwinObserver {
    private let name: String
    private let handler: () -> Void
    private var active = true

    init(name: String, handler: @escaping () -> Void) {
        self.name = name
        self.handler = handler
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let observer = Unmanaged.passUnretained(self).toOpaque()
        CFNotificationCenterAddObserver(
            center,
            observer,
            { _, observer, _, _, _ in
                guard let observer else { return }
                let me = Unmanaged<DarwinObserver>.fromOpaque(observer).takeUnretainedValue()
                DispatchQueue.main.async {
                    if me.active { me.handler() }
                }
            },
            name as CFString,
            nil,
            .deliverImmediately
        )
    }

    deinit {
        stop()
    }

    func stop() {
        guard active else { return }
        active = false
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterRemoveObserver(
            center,
            Unmanaged.passUnretained(self).toOpaque(),
            CFNotificationName(name as CFString),
            nil
        )
    }
}
