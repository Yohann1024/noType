import SwiftUI

@main
struct noTypeApp: App {
    @StateObject private var store = AppStore.shared
    @StateObject private var coordinator = DictationCoordinator.shared
    @StateObject private var memory = MemoryService.shared
    @StateObject private var learning = IOSLearningEngine.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            MainTabView()
                .environmentObject(store)
                .environmentObject(coordinator)
                .environmentObject(memory)
                .environmentObject(learning)
                .onOpenURL { url in
                    handleDeepLink(url)
                }
                .onChange(of: scenePhase) { _, newPhase in
                    if newPhase == .active {
                        store.reloadFromDisk()
                        memory.refreshPermissions()
                        Task { await learning.consumeKeyboardCorrection() }
                        // 只要麦克风已授权，打开 noType 自动静默保活后台音频会话，切去微信即可免跳转直录
                        if store.settings.onboardingDone && SpeechEngine.micAuthorized && !coordinator.isKeyboardArmed {
                            coordinator.armForKeyboard(silent: true)
                        }
                    }
                }
        }
    }

    @MainActor
    private func handleDeepLink(_ url: URL) {
        guard url.scheme?.lowercased() == "notype" else { return }
        let host = url.host?.lowercased() ?? ""
        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let modeParam = comps?.queryItems?.first(where: { $0.name == "mode" })?.value
        let mode = modeParam.flatMap(InputMode.init(rawValue:))

        switch host {
        case "arm":
            coordinator.armForKeyboard()
        case "record", "dictate":
            if !coordinator.isKeyboardArmed {
                coordinator.armForKeyboard(silent: true)
            }
            coordinator.showToast("已经在录了。点左上角回到刚才的应用，接着说就行", duration: 6)
            coordinator.start(mode: mode ?? .dictate, fromKeyboard: false, useBridge: true)
        case "translate":
            coordinator.start(mode: .translate, fromKeyboard: false)
        case "ask":
            coordinator.start(mode: .ask, fromKeyboard: false)
        default:
            break
        }
    }
}
