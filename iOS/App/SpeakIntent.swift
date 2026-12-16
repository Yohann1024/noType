import AppIntents

/// 给「操作按钮」「轻点背面」、Siri 和快捷指令用：一按就开始说，说完自动复制
struct StartSpeakingIntent: AppIntent {
    static var title: LocalizedStringResource = "开始说话"
    static var description = IntentDescription("打开 noType 并开始录音，说完自动整理并复制。再次运行则结束录音。")
    static var openAppWhenRun = true

    @MainActor func perform() async throws -> some IntentResult {
        let c = DictationCoordinator.shared
        switch c.phase {
        case .recording: c.finish()
        case .idle: c.start(mode: .dictate)
        case .processing: break
        }
        return .result()
    }
}

struct NoTypeShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: StartSpeakingIntent(), phrases: ["用 \(.applicationName) 说话", "\(.applicationName) 开始说话"], shortTitle: "开始说话", systemImageName: "waveform")
    }
}
