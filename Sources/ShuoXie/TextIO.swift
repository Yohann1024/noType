import AppKit
import AVFoundation
import ApplicationServices

struct FocusedTextSnapshot {
    let appName: String
    let pid: pid_t
    let element: AXUIElement
    let value: String
    let selectedRange: CFRange?
}

/// 当前输入上下文（窗口标题 + 光标前后文本），用于提升专有名词识别、错听修复与上下文衔接
struct InputContext {
    var appName: String = ""
    var windowTitle: String = ""
    var beforeCursor: String = ""
    var afterCursor: String = ""
    var screen: String = ""   // 当前窗口里看得见的文字，只在本机用来挑词，不发给 AI

    var isEmpty: Bool {
        windowTitle.isEmpty && beforeCursor.isEmpty && afterCursor.isEmpty
    }
}

enum TextIO {
    static let syntheticEventTag: Int64 = 0x53585041  // "SXPA"
    static var frontAppName: String { NSWorkspace.shared.frontmostApplication?.localizedName ?? "" }

    static func pressReturn() {
        let src = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] {
            guard let ev = CGEvent(keyboardEventSource: src, virtualKey: 36, keyDown: down) else { continue }
            ev.flags = []
            ev.setIntegerValueField(.eventSourceUserData, value: syntheticEventTag)
            ev.post(tap: .cghidEventTap)
        }
    }

    /// 完整 4 步组合键（按下修饰键 → 按下主键 → 松开主键 → 松开修饰键），兼容微信 4.x (Qt)、Electron、AppKit 等所有框架
    private static func postCmdKey(_ code: CGKeyCode, completion: (() -> Void)? = nil) {
        let src = CGEventSource(stateID: .combinedSessionState)
        let cmdKey: CGKeyCode = 55  // Left Command

        func emit(_ key: CGKeyCode, down: Bool, flags: CGEventFlags) {
            guard let ev = CGEvent(keyboardEventSource: src, virtualKey: key, keyDown: down) else { return }
            ev.flags = flags
            ev.setIntegerValueField(.eventSourceUserData, value: syntheticEventTag)
            ev.post(tap: .cghidEventTap)
        }

        emit(cmdKey, down: true, flags: .maskCommand)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.015) {
            emit(code, down: true, flags: .maskCommand)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.020) {
                emit(code, down: false, flags: .maskCommand)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.015) {
                    emit(cmdKey, down: false, flags: [])
                    completion?()
                }
            }
        }
    }

    /// 把文字输入到当前光标处：
    /// 1. 若表情框或「说写」自身抢走了焦点，先激活回录音前的目标应用
    /// 2. 写入剪贴板并等待 45ms，再发送完整 4 步 ⌘V（兼容微信 4.x Qt）
    /// 3. 若可通过辅助功能校验且发现未上屏，自动依次尝试「编辑 → 粘贴」菜单项与 AX 直接写入
    /// 4. 全部失败时保留剪贴板内容并回调提示，确保文字绝不丢失
    static func insert(
        _ text: String,
        targetApp: NSRunningApplication? = nil,
        beforeSnapshot: FocusedTextSnapshot? = nil,
        onFallbackNotice: ((String) -> Void)? = nil
    ) {
        guard !text.isEmpty else { return }

        // 若当前前台是系统表情框或「说写」自己，切回录音前正在用的应用
        var activateDelay: TimeInterval = 0
        if let target = targetApp, !target.isTerminated {
            let frontBid = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
            let stolenFocus = frontBid.isEmpty
                || frontBid == Bundle.main.bundleIdentifier
                || frontBid.contains("CharacterPalette")
            if stolenFocus && target.bundleIdentifier != Bundle.main.bundleIdentifier {
                target.activate()
                activateDelay = 0.14
            }
        }

        let pb = NSPasteboard.general
        let saved = pb.pasteboardItems?.compactMap { item -> NSPasteboardItem? in
            let copy = NSPasteboardItem()
            for t in item.types { if let d = item.data(forType: t) { copy.setData(d, forType: t) } }
            return copy
        } ?? []

        pb.clearContents()
        pb.setString(text, forType: .string)
        let mine = pb.changeCount

        let restoreClipboard: (TimeInterval) -> Void = { delay in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                guard pb.changeCount == mine else { return }
                pb.clearContents()
                if !saved.isEmpty { pb.writeObjects(saved) }
            }
        }

        // 等剪贴板同步 + 目标应用焦点稳定后再发 ⌘V
        DispatchQueue.main.asyncAfter(deadline: .now() + activateDelay + 0.045) {
            postCmdKey(9) {
                // 仅当目标控件是能可靠回读 AXValue 的输入框（避免 Electron/Web 富文本编辑器 AXValue 恒为空导致误触发二次粘贴）
                guard let snap = beforeSnapshot, Self.isReliableAXValueField(snap) else {
                    restoreClipboard(1.0)
                    return
                }

                // 320ms 后检查目标输入框文本或光标位置是否已变化
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.32) {
                    if Self.didPasteLand(snap: snap) {
                        restoreClipboard(0.8)
                        return
                    }

                    // 兜底 1：通过辅助功能直接触发目标应用菜单栏的「编辑 → 粘贴（⌘V）」
                    let pid = targetApp?.processIdentifier ?? snap.pid
                    if triggerMenuPaste(pid: pid) {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                            if Self.didPasteLand(snap: snap) {
                                restoreClipboard(0.6)
                                return
                            }
                            finishWithAXDirectFallback(text: text, snap: snap, restoreClipboard: restoreClipboard, onFallbackNotice: onFallbackNotice)
                        }
                    } else {
                        finishWithAXDirectFallback(text: text, snap: snap, restoreClipboard: restoreClipboard, onFallbackNotice: onFallbackNotice)
                    }
                }
            }
        }
    }

    /// 判断该 AX 控件是否能可靠回读文本变化（排除 Chromium/Electron 富文本编辑器这类 AXValue 恒为空的控件）
    private static func isReliableAXValueField(_ snap: FocusedTextSnapshot) -> Bool {
        var domRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(snap.element, "AXDOMIdentifier" as CFString, &domRef) == .success {
            return false
        }
        var roleRef: CFTypeRef?
        let role = (AXUIElementCopyAttributeValue(snap.element, kAXRoleAttribute as CFString, &roleRef) == .success) ? (roleRef as? String ?? "") : ""
        if role == "AXWebArea" || role == "AXGroup" { return false }
        // 若插入前 AXValue 为空且有子元素（典型富文本编辑框），不做二次粘贴兜底，避免重复上屏
        if snap.value.isEmpty {
            var childrenRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(snap.element, kAXChildrenAttribute as CFString, &childrenRef) == .success,
               let children = childrenRef as? [Any], !children.isEmpty {
                return false
            }
        }
        return true
    }

    private static func didPasteLand(snap: FocusedTextSnapshot) -> Bool {
        if let nowVal = readDirectAXValue(snap.element), nowVal != snap.value { return true }
        if let oldRange = snap.selectedRange, let newRange = readSelectedRange(snap.element),
           newRange.location != oldRange.location || newRange.length != oldRange.length {
            return true
        }
        return false
    }

    private static func finishWithAXDirectFallback(
        text: String,
        snap: FocusedTextSnapshot,
        restoreClipboard: @escaping (TimeInterval) -> Void,
        onFallbackNotice: ((String) -> Void)?
    ) {
        // 兜底 2：直接通过 kAXSelectedTextAttribute 写入光标处
        if AXUIElementSetAttributeValue(snap.element, kAXSelectedTextAttribute as CFString, text as CFString) == .success {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                if let nowVal = readDirectAXValue(snap.element), nowVal != snap.value {
                    restoreClipboard(0.5)
                    return
                }
                // 兜底 3：仍未上屏，保留剪贴板内容不覆盖，并轻提示用户按 ⌘V
                onFallbackNotice?("已复制到剪贴板，按 ⌘V 即可粘贴")
            }
        } else {
            onFallbackNotice?("已复制到剪贴板，按 ⌘V 即可粘贴")
        }
    }

    /// 查找并触发目标应用菜单栏中的「粘贴（⌘V）」菜单项（不依赖中英文菜单名称）
    private static func triggerMenuPaste(pid: pid_t) -> Bool {
        guard pid > 0, AXIsProcessTrusted() else { return false }
        let appEl = AXUIElementCreateApplication(pid)
        var menuBarRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXMenuBarAttribute as CFString, &menuBarRef) == .success,
              let menuBar = menuBarRef else { return false }

        var topItemsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(menuBar as! AXUIElement, kAXChildrenAttribute as CFString, &topItemsRef) == .success,
              let topItems = topItemsRef as? [AXUIElement] else { return false }

        for barItem in topItems {
            var subMenusRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(barItem, kAXChildrenAttribute as CFString, &subMenusRef) == .success,
                  let subMenus = subMenusRef as? [AXUIElement] else { continue }
            for menu in subMenus {
                var itemsRef: CFTypeRef?
                guard AXUIElementCopyAttributeValue(menu, kAXChildrenAttribute as CFString, &itemsRef) == .success,
                      let items = itemsRef as? [AXUIElement] else { continue }
                for item in items {
                    var cmdCharRef: CFTypeRef?
                    guard AXUIElementCopyAttributeValue(item, kAXMenuItemCmdCharAttribute as CFString, &cmdCharRef) == .success,
                          let cmdChar = cmdCharRef as? String,
                          cmdChar.uppercased() == "V" else { continue }
                    // 确认修饰键只有 ⌘（kAXMenuItemCmdModifiersAttribute == 0 表示纯 ⌘，无 Shift/Opt/Ctrl）
                    var modsRef: CFTypeRef?
                    let mods = (AXUIElementCopyAttributeValue(item, kAXMenuItemCmdModifiersAttribute as CFString, &modsRef) == .success)
                        ? (modsRef as? Int ?? 0) : 0
                    if mods == 0 {
                        var enabledRef: CFTypeRef?
                        if AXUIElementCopyAttributeValue(item, kAXEnabledAttribute as CFString, &enabledRef) == .success,
                           let enabled = enabledRef as? Bool, !enabled {
                            continue
                        }
                        if AXUIElementPerformAction(item, kAXPressAction as CFString) == .success {
                            return true
                        }
                    }
                }
            }
        }
        return false
    }

    /// 采集当前窗口标题和光标前后文（自动跳过密码框）
    /// 别的软件卡住时最多等 0.6 秒，默认会等 6 秒
    static func limitWait() { AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.6) }

    static func captureInputContext() -> InputContext {
        let front = NSWorkspace.shared.frontmostApplication
        let appName = front?.localizedName ?? ""
        var ctx = InputContext(appName: appName)
        guard AXIsProcessTrusted() else { return ctx }

        // 1. 当前活动窗口标题
        if let pid = front?.processIdentifier {
            let appEl = AXUIElementCreateApplication(pid)
            var winRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(appEl, kAXFocusedWindowAttribute as CFString, &winRef) == .success,
               let win = winRef {
                var titleRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(win as! AXUIElement, kAXTitleAttribute as CFString, &titleRef) == .success,
                   let title = titleRef as? String {
                    let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !clean.isEmpty { ctx.windowTitle = String(clean.prefix(80)) }
                }
            }
        }

        // 2. 当前输入框光标前后文（跳过安全密码框）
        guard let snap = focusedTextSnapshot(), !snap.value.isEmpty else { return ctx }
        let text = snap.value
        if let sel = snap.selectedRange, sel.location >= 0 {
            let utf16 = text.utf16
            let startOffset = min(sel.location, utf16.count)
            let endOffset = min(sel.location + max(0, sel.length), utf16.count)
            if let s16 = utf16.index(utf16.startIndex, offsetBy: startOffset, limitedBy: utf16.endIndex),
               let e16 = utf16.index(utf16.startIndex, offsetBy: endOffset, limitedBy: utf16.endIndex),
               let startIdx = s16.samePosition(in: text),
               let endIdx = e16.samePosition(in: text) {
                ctx.beforeCursor = String(text[..<startIdx].suffix(240))
                ctx.afterCursor = String(text[endIdx...].prefix(120))
                return ctx
            }
        }
        ctx.beforeCursor = String(text.suffix(240))
        return ctx
    }

    /// 当前窗口里看得见的文字。只留在内存里给本机挑词，不保存、不发送；读太久就停
    static func visibleText(maxChars: Int = 8000, seconds: Double = 0.8) -> String {
        guard AXIsProcessTrusted(), let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return "" }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        var win: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &win) == .success, let win else { return "" }
        let stop = Date().addingTimeInterval(seconds)
        var queue = [win as! AXUIElement], next = 0, chars = 0
        var out: [String] = []
        let keys = [kAXRoleAttribute, kAXSubroleAttribute, kAXValueAttribute, kAXTitleAttribute, kAXVisibleChildrenAttribute, kAXChildrenAttribute] as CFArray
        while next < queue.count, next < 4000, chars < maxChars, Date() < stop {
            let el = queue[next]; next += 1
            var ref: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(el, keys, AXCopyMultipleAttributeOptions(), &ref) == .success, let v = ref as? [AnyObject], v.count == 6 else { continue }
            if (v[1] as? String) == "AXSecureTextField" { continue }
            for s in [v[2] as? String, v[3] as? String] {
                guard let s, s.count >= 2 else { continue }
                out.append(String(s.prefix(1500))); chars += min(s.count, 1500)
            }
            let kids = (v[4] as? [AXUIElement]) ?? (v[5] as? [AXUIElement]) ?? []
            queue.append(contentsOf: kids.prefix(400))
        }
        return out.joined(separator: "\n")
    }

    /// 读取当前聚焦输入框的快照（用于监听用户粘贴后的手动纠正；自动跳过密码框）
    static func focusedTextSnapshot() -> FocusedTextSnapshot? {
        guard AXIsProcessTrusted() else { return nil }
        let sys = AXUIElementCreateSystemWide()
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(sys, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let el = focused else { return nil }
        let axEl = el as! AXUIElement

        // 绝不读取密码框内容
        var subroleRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(axEl, kAXSubroleAttribute as CFString, &subroleRef) == .success,
           let subrole = subroleRef as? String, subrole == "AXSecureTextField" {
            return nil
        }

        guard let value = readTextValue(axEl) else { return nil }

        var pid: pid_t = 0
        AXUIElementGetPid(axEl, &pid)
        let appName = NSRunningApplication(processIdentifier: pid)?.localizedName ?? frontAppName
        let range = readSelectedRange(axEl)
        return FocusedTextSnapshot(appName: appName, pid: pid, element: axEl, value: value, selectedRange: range)
    }

    /// 仅读取 kAXValueAttribute（用于粘贴校验）
    static func readDirectAXValue(_ element: AXUIElement) -> String? {
        var val: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &val) == .success,
              let s = val as? String else { return nil }
        return s
    }

    /// 读取文本内容：优先读 kAXValueAttribute；若为空（如 Electron / Chromium / 富文本编辑器），递归收集子节点 AXStaticText
    static func readTextValue(_ element: AXUIElement) -> String? {
        let direct = readDirectAXValue(element)
        if let s = direct, !s.isEmpty { return s }
        var pieces: [String] = []
        var visited = 0
        collectChildText(element, depth: 0, visited: &visited, out: &pieces)
        if !pieces.isEmpty {
            return pieces.joined(separator: "\n")
        }
        return direct
    }

    private static func collectChildText(_ el: AXUIElement, depth: Int, visited: inout Int, out: inout [String]) {
        guard depth <= 4, visited < 48 else { return }
        visited += 1
        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AXUIElement] else { return }
        for child in children {
            guard visited < 48 else { return }
            var roleRef: CFTypeRef?
            let role = (AXUIElementCopyAttributeValue(child, kAXRoleAttribute as CFString, &roleRef) == .success) ? (roleRef as? String ?? "") : ""
            if role == "AXStaticText" || role == "AXTextField" || role == "AXTextArea" {
                if let v = readDirectAXValue(child), !v.isEmpty {
                    out.append(v)
                    continue
                }
            }
            collectChildText(child, depth: depth + 1, visited: &visited, out: &out)
        }
    }

    static func readSelectedRange(_ element: AXUIElement) -> CFRange? {
        var val: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &val) == .success,
              let axVal = val, CFGetTypeID(axVal) == AXValueGetTypeID() else { return nil }
        var range = CFRange(location: 0, length: 0)
        guard AXValueGetValue(axVal as! AXValue, .cfRange, &range) else { return nil }
        return range
    }

    static func isElementStillFocused(_ element: AXUIElement) -> Bool {
        let sys = AXUIElementCreateSystemWide()
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(sys, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let el = focused else { return false }
        return CFEqual(el, element)
    }

    /// 读取当前选中的文字。先用辅助功能接口，读不到再用 ⌘C 兜底
    static func selectedText() async -> String {
        let sys = AXUIElementCreateSystemWide()
        var focused: CFTypeRef?
        if AXUIElementCopyAttributeValue(sys, kAXFocusedUIElementAttribute as CFString, &focused) == .success, let el = focused {
            var val: CFTypeRef?
            if AXUIElementCopyAttributeValue(el as! AXUIElement, kAXSelectedTextAttribute as CFString, &val) == .success,
               let s = val as? String {
                return s  // 接口可用：空就是真的没选中
            }
        }
        let pb = NSPasteboard.general
        let saved = pb.string(forType: .string)
        let before = pb.changeCount
        postCmdKey(8)
        try? await Task.sleep(nanoseconds: 220_000_000)
        guard pb.changeCount != before else { return "" }
        let sel = pb.string(forType: .string) ?? ""
        pb.clearContents()
        if let saved { pb.setString(saved, forType: .string) }
        return sel
    }

    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// 安全读取当前剪贴板纯文本（供「随便问」引用「刚才复制的内容」；自动过滤 API Key / JWT / 私钥等敏感凭据）
    static func safeClipboardContext(maxChars: Int = 2400) -> String {
        guard let raw = NSPasteboard.general.string(forType: .string) else { return "" }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 12000 else { return "" }
        let lower = trimmed.lowercased()
        let secretPrefixes = ["sk-", "ghp_", "gho_", "xoxb-", "xoxp-", "aiza", "-----begin ", "eyj"]
        if secretPrefixes.contains(where: { lower.hasPrefix($0) || lower.contains("\n" + $0) }) {
            return ""
        }
        // 单行超长无空格随机串大概率是 Token / 密码，不传给模型
        if !trimmed.contains(where: { $0.isWhitespace }) && trimmed.count >= 32 && trimmed.allSatisfy({ $0.isASCII }) {
            return ""
        }
        return String(trimmed.prefix(maxChars))
    }

    /// 光标前后文智能衔接（对标 Wispr Flow / Willow Voice）：
    /// 1. 光标前是英文/数字且无空格、新输出也以英文/数字开头时自动补 1 个空格
    /// 2. 光标前已有句末标点或逗号时，避免新输出开头出现多余重复标点
    /// 3. 光标后紧接正文（插在句子中间）时，自动去掉新输出末尾多余的句号
    static func smartStitch(_ text: String, beforeCursor: String, afterCursor: String) -> String {
        var out = text
        guard !out.isEmpty else { return out }

        let before = beforeCursor.trimmingCharacters(in: CharacterSet.newlines)
        let after = afterCursor.trimmingCharacters(in: .whitespaces)

        if let lastBefore = before.last, let firstOut = out.first {
            // 避免重复开头标点
            let dupPunc: Set<Character> = ["，", "。", "、", "；", "：", ",", ".", ";", ":"]
            if dupPunc.contains(lastBefore) && dupPunc.contains(firstOut) {
                out.removeFirst()
            }
            // 英文单词/数字紧贴拼接时自动加空格
            if let f = out.first, lastBefore.isASCII && (lastBefore.isLetter || lastBefore.isNumber),
               f.isASCII && (f.isLetter || f.isNumber) {
                out = " " + out
            }
        }

        // 插在句中（光标后紧跟非换行正文）时，去掉句末多余句号
        if let firstAfter = after.first, !firstAfter.isNewline,
           out.hasSuffix("。") && !out.contains("\n") {
            out.removeLast()
        }

        return out
    }
}

enum Sounds {
    /// 只在内存中缓存音频字节 Data；每次播放都新建 AVAudioPlayer(data:)，
    /// 彻底避免 macOS 切换音频输出设备（扬声器/耳机/外接麦）后缓存的 player 绑定到旧设备而哑火！
    private static var dataCache: [String: Data] = [:]
    private static var activePlayers: [AVAudioPlayer] = []

    /// 启动时把音频文件读进内存，按 Fn 时零磁盘 IO、0ms 响应
    static func preload() {
        DispatchQueue.main.async {
            for name in ["crisp_start", "crisp_stop", "crisp_cancel", "morph_start", "morph_stop", "morph_cancel"] {
                _ = resourceData(name: name, ext: "wav")
            }
            for sys in ["Tink", "Pop", "Basso"] {
                _ = systemSoundData(named: sys)
            }
        }
    }

    private static func resourceData(name: String, ext: String) -> Data? {
        let key = "\(name).\(ext)"
        if let d = dataCache[key] { return d }
        var url = Bundle.main.url(forResource: name, withExtension: ext)
        if url == nil {
            let candidates = [
                URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Resources/\(key)"),
                FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Projects/shuoxie/Resources/\(key)"),
            ]
            url = candidates.first { FileManager.default.fileExists(atPath: $0.path) }
        }
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        dataCache[key] = data
        return data
    }

    private static func systemSoundData(named name: String) -> Data? {
        let key = "sys_\(name)"
        if let d = dataCache[key] { return d }
        let url = URL(fileURLWithPath: "/System/Library/Sounds/\(name).aiff")
        guard let data = try? Data(contentsOf: url) else { return nil }
        dataCache[key] = data
        return data
    }

    private static func fire(_ data: Data?, volume: Float = 0.92, force: Bool = false) {
        guard force || AppState.shared.settings.sounds,
              ProcessInfo.processInfo.environment["SHUOXIE_SILENT"] == nil,
              let data else { return }
        DispatchQueue.main.async {
            guard let p = try? AVAudioPlayer(data: data) else { return }
            p.volume = volume
            p.prepareToPlay()
            activePlayers.append(p)
            p.play()
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0.8, p.duration + 0.3)) {
                activePlayers.removeAll { $0 === p }
            }
        }
    }

    static func start(force: Bool = false) {
        switch AppState.shared.settings.soundStyle {
        case .crisp:
            fire(resourceData(name: "crisp_start", ext: "wav") ?? systemSoundData(named: "Tink"), volume: 0.88, force: force)
        case .morph:
            fire(resourceData(name: "morph_start", ext: "wav") ?? systemSoundData(named: "Tink"), volume: 0.90, force: force)
        case .system:
            fire(systemSoundData(named: "Tink"), volume: 0.85, force: force)
        }
    }

    static func stop(force: Bool = false) {
        switch AppState.shared.settings.soundStyle {
        case .crisp:
            fire(resourceData(name: "crisp_stop", ext: "wav") ?? systemSoundData(named: "Pop"), volume: 0.86, force: force)
        case .morph:
            fire(resourceData(name: "morph_stop", ext: "wav") ?? systemSoundData(named: "Pop"), volume: 0.90, force: force)
        case .system:
            fire(systemSoundData(named: "Pop"), volume: 0.85, force: force)
        }
    }

    static func cancel(force: Bool = false) {
        switch AppState.shared.settings.soundStyle {
        case .crisp:
            fire(resourceData(name: "crisp_cancel", ext: "wav") ?? systemSoundData(named: "Pop"), volume: 0.80, force: force)
        case .morph:
            fire(resourceData(name: "morph_cancel", ext: "wav") ?? systemSoundData(named: "Pop"), volume: 0.85, force: force)
        case .system:
            fire(systemSoundData(named: "Pop"), volume: 0.80, force: force)
        }
    }

    static func error(force: Bool = false) {
        fire(systemSoundData(named: "Basso"), volume: 0.85, force: force)
    }
}

enum Permissions {
    static var accessibility: Bool { AXIsProcessTrusted() }
    static func promptAccessibility() {
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }
    static func openSettings(_ pane: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }

    /// 检查 macOS 系统「按下 🌐/Fn 键时」是否可能导致弹出表情符号框。
    /// com.apple.HIToolbox 的 AppleFnUsageType: 0=不执行任何操作, 1=切换输入法, 2=显示表情与符号（多数 Mac 默认）, 3=开始听写
    static var fnUsageType: Int? {
        CFPreferencesAppSynchronize("com.apple.HIToolbox" as CFString)
        return CFPreferencesCopyAppValue("AppleFnUsageType" as CFString, "com.apple.HIToolbox" as CFString) as? Int
    }

    /// 返回 true 表示按下 Fn/🌐 键可能触发系统表情框或系统听写
    static var isSystemFnConflict: Bool {
        guard let v = fnUsageType else { return true }  // 未设置时 macOS 默认弹出表情框
        return v != 0
    }

    /// 一键将系统「按下 🌐 键时」设为「不执行任何操作」（仍可用 ⌃⌘Space 打开表情框）
    static func disableSystemFnAction() {
        CFPreferencesSetAppValue("AppleFnUsageType" as CFString, 0 as CFNumber, "com.apple.HIToolbox" as CFString)
        CFPreferencesAppSynchronize("com.apple.HIToolbox" as CFString)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
        p.arguments = ["write", "com.apple.HIToolbox", "AppleFnUsageType", "-int", "0"]
        try? p.run()
        p.waitUntilExit()
        // 重启输入法/表情框守护进程，尽量立即生效（部分 macOS 版本仍需在「系统设置 → 键盘」里手动点选一次刷新 WindowServer 缓存）
        let k = Process()
        k.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        k.arguments = ["CharacterPalette", "TextInputMenuAgent", "TextInputSwitcher"]
        try? k.run()
        k.waitUntilExit()
    }

    static func openKeyboardSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }
}
