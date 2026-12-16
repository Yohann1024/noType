import AppKit
import SwiftUI
import AVFoundation
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var controller: Controller!
    var window: NSWindow?
    var statusItem: NSStatusItem!
    var tapTimer: Timer?

    func applicationDidFinishLaunching(_ note: Notification) {
        let st = AppState.shared
        controller = Controller()
        NSApp.setActivationPolicy(st.settings.showInDock ? .regular : .accessory)
        buildMenus()

        st.onSettingsChanged = { [weak self] old in
            let s = AppState.shared.settings
            if s.showInDock != old.showInDock {
                NSApp.setActivationPolicy(s.showInDock ? .regular : .accessory)
                if !s.showInDock { self?.showWindow() }
            }
            if s.launchAtLogin != old.launchAtLogin {
                do { if s.launchAtLogin { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
                catch { NSLog("开机启动设置失败：\(error.localizedDescription)") }
            }
            if s.historyRetention != old.historyRetention { AppState.shared.pruneHistory() }
            if s.asrBackend != old.asrBackend {
                if s.asrBackend == .local {
                    LocalASR.shared.preloadIfNeeded()
                } else {
                    Task { await LocalASR.shared.unloadModel() }
                }
            } else if s.asrBackend == .local && (s.localASRModel != old.localASRModel || s.hfMirror != old.hfMirror) {
                Task { try? await LocalASR.shared.loadModel(modelID: s.localASRModel, hfMirror: s.hfMirror) }
            }
        }

        // 预加载机械变形音效 & 后台预热本地 Cohere Transcribe 2 Nano (MLX) 模型
        Sounds.preload()
        LocalASR.shared.preloadIfNeeded()

        if st.settings.onboardingDone {
            AVCaptureDevice.requestAccess(for: .audio) { _ in }
            if !Permissions.accessibility { Permissions.promptAccessibility() }
        }
        // 辅助功能权限给了之后才能装上键盘监听，没给就一直等
        if !controller.hotkeys.start() {
            tapTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] t in
                if Permissions.accessibility, self?.controller.hotkeys.start() == true { t.invalidate() }
            }
        }
        showWindow()
    }

    private func buildMenus() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "waveform", accessibilityDescription: "noType")
        let menu = NSMenu()
        menu.addItem(withTitle: "打开 noType", action: #selector(showWindow), keyEquivalent: "")
        menu.addItem(withTitle: "粘贴上一条", action: #selector(pasteLast), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu

        // 主菜单：让主窗口里的复制粘贴、关闭窗口快捷键可用
        let main = NSMenu()
        let appItem = NSMenuItem(); main.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "退出 noType", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        let editItem = NSMenuItem(); main.addItem(editItem)
        let edit = NSMenu(title: "编辑")
        edit.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        let winItem = NSMenuItem(); main.addItem(winItem)
        let win = NSMenu(title: "窗口")
        win.addItem(withTitle: "关闭", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        winItem.submenu = win
        NSApp.mainMenu = main
    }

    @objc func showWindow() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 640),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.title = "noType"
            w.titleVisibility = .hidden
            w.titlebarAppearsTransparent = true
            w.isMovableByWindowBackground = true
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: MainView(controller: controller))
            w.center()
            w.delegate = self
            window = w
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc func pasteLast() {
        // 菜单收起、焦点回到原来的应用后再粘贴
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.controller.pasteLast() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ note: Notification) {
        CorrectionMonitor.shared.finalizeNow()
        LocalASR.shared.stop()
        AudioDevices.unmuteOutput()
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
