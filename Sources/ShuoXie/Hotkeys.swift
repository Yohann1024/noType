import AppKit
import CoreGraphics

/// 全局快捷键。交互规则与 Typeless 对齐：
/// - 按住听写键说话，松开结束（按住说）
/// - 轻点一下听写键进入免提，再点一下结束
/// - 听写键 + 组合键（默认 Fn+Space / Fn+Shift）进入随便问 / 翻译，松手后保持录音，再按听写键结束
/// - Esc 取消
/// - 当 Fn/🌐 被「说写」消费时吞掉对应的 flagsChanged 事件，尽量阻止系统弹出表情符号框
final class HotkeyManager {
    enum Action {
        case start(Mode)
        case switchMode(Mode)
        case handsFree
        case finish
        case cancel(silent: Bool)
        case pasteLast
    }

    var handler: ((Action) -> Void)?
    // 按键监听跑在自己的线程上，主线程再忙也不会漏掉按下和松开；下面的状态都要拿着锁访问
    private let lock = NSRecursiveLock()
    private func locked<T>(_ f: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return f() }
    private var _processing = false
    /// 是否正在处理（转写/润色中），用来让 Esc 能取消
    var processing: Bool { get { locked { _processing } } set { locked { _processing = newValue } } }
    private var _capture: ((Shortcut?) -> Void)?
    /// 设置页录制新快捷键时使用，在主线程回调
    var capture: ((Shortcut?) -> Void)? { get { locked { _capture } } set { locked { _capture = newValue } } }
    private var s = Settings()
    /// 设置改了之后同步一份过来
    func update(_ new: Settings) { locked { s = new } }
    /// 用户按下回车（发送消息/确认）时的只读回调，用于提交前捕获手动纠正
    var onSubmitKey: (() -> Void)?
    private(set) var running = false

    private enum Phase { case idle, held, handsFree }
    private var phase = Phase.idle
    private var mods: UInt = 0
    private var heldSince = Date()
    private var heldBase: UInt = 0       // 触发录音的那组修饰键
    private var heldMode = Mode.dictate
    private var combo = false            // 用过组合键 → 松手后转免提
    private var swallowKey: Int?         // 被吞掉的普通键，对应的重复和抬起也吞掉
    private var swallowFnRelease = false // 刚刚吞掉了 Fn 按下，对应的松开也吞掉以防弹表情框
    private var capturePeak: UInt = 0
    private var tap: CFMachPort?
    private let tapThreshold = 0.35

    func start() -> Bool {
        guard tap == nil else { return true }
        let mask = (1 << CGEventType.flagsChanged.rawValue) | (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
        let cb: CGEventTapCallBack = { _, type, event, refcon in
            let me = Unmanaged<HotkeyManager>.fromOpaque(refcon!).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                me.recover()
                return Unmanaged.passUnretained(event)
            }
            return me.locked({ me.handle(type, event) }) ? nil : Unmanaged.passUnretained(event)
        }
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                        eventsOfInterest: CGEventMask(mask), callback: cb,
                                        userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        tap = t
        let src = CFMachPortCreateRunLoopSource(nil, t, 0)
        let th = Thread {
            CFRunLoopAddSource(CFRunLoopGetCurrent(), src, .commonModes)
            CGEvent.tapEnable(tap: t, enable: true)
            CFRunLoopRun()
        }
        th.name = "noType.hotkeys"
        th.qualityOfService = .userInteractive
        th.start()
        running = true
        // 睡眠唤醒后系统偶尔会悄悄停掉监听，隔几秒看一眼
        Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            if !CGEvent.tapIsEnabled(tap: t) { self?.recover() }
        }
        return true
    }

    /// 监听被系统停过：重新打开，并按键盘现在的真实状态补上漏掉的松手
    private func recover() {
        if let t = tap { CGEvent.tapEnable(tap: t, enable: true) }
        resync(HotkeyManager.modsFrom(CGEventSource.flagsState(.combinedSessionState)))
    }

    func resync(_ now: UInt) {
        locked {
            swallowKey = nil
            // 只补松开，不补按下，免得凭空开始录音
            if now & mods != mods { _ = flagsChanged(now & mods, keycode: -1) }
            swallowFnRelease = swallowFnRelease && now & Shortcut.fn != 0
        }
    }

    /// 外部（悬浮条按钮、菜单）结束或取消后，把状态机拉回空闲
    func reset() { locked { phase = .idle; combo = false } }

    /// 外部（悬浮条按钮）发起免提录音时同步状态
    func enterHandsFree() { locked { phase = .handsFree } }

    private static func modsFrom(_ f: CGEventFlags) -> UInt {
        var m: UInt = 0
        if f.contains(.maskSecondaryFn) { m |= Shortcut.fn }
        if f.contains(.maskControl) { m |= Shortcut.ctrl }
        if f.contains(.maskAlternate) { m |= Shortcut.opt }
        if f.contains(.maskShift) { m |= Shortcut.shift }
        if f.contains(.maskCommand) { m |= Shortcut.cmd }
        return m
    }

    /// 返回 true 表示吞掉这个事件
    func handle(_ type: CGEventType, _ e: CGEvent) -> Bool {
        // 放行「说写」自己合成的 ⌘V / ⌘C 事件，避免误拦截
        if e.getIntegerValueField(.eventSourceUserData) == TextIO.syntheticEventTag {
            return false
        }
        let code = Int(e.getIntegerValueField(.keyboardEventKeycode))
        switch type {
        case .flagsChanged: return flagsChanged(HotkeyManager.modsFrom(e.flags), keycode: code)
        case .keyDown: return keyDown(code)
        case .keyUp:
            if swallowKey == code { swallowKey = nil; return true }
            return false
        default: return false
        }
    }

    /// 异步派发给 Controller，确保 CGEventTap 回调永远在微秒级返回，不会被系统因超时自动禁用
    private func emit(_ action: Action) {
        DispatchQueue.main.async { [weak self] in
            self?.handler?(action)
        }
    }

    private func isFnKey(_ code: Int) -> Bool {
        code == 63 || code == 179
    }

    private func flagsChanged(_ new: UInt, keycode: Int) -> Bool {
        let old = mods
        mods = new
        let pressed = new & ~old != 0
        let fnReleased = (old & Shortcut.fn != 0) && (new & Shortcut.fn == 0)

        if let cap = _capture {
            if pressed { capturePeak |= new }
            if new == 0, capturePeak != 0 {
                let sc = Shortcut(mods: capturePeak, key: nil)
                capturePeak = 0
                _capture = nil
                DispatchQueue.main.async { cap(sc) }
            }
            return isFnKey(keycode)
        }

        // 若之前吞掉了 Fn 按下，对应的松开事件也一并吞掉
        var shouldSwallow = false
        if fnReleased && swallowFnRelease {
            swallowFnRelease = false
            shouldSwallow = true
        }

        switch phase {
        case .idle:
            guard pressed else { return shouldSwallow }
            // 先配更具体的组合，再配听写键
            let candidates: [(Shortcut, Mode)] = [(s.scTranslate, .translate), (s.scAsk, .ask), (s.scDictate, .dictate)]
            for (sc, mode) in candidates where sc.key == nil && sc.mods != 0 && sc.mods == new {
                phase = .held
                heldSince = Date()
                heldBase = new
                heldMode = mode
                combo = mode != .dictate
                emit(.start(mode))
                if sc.mods & Shortcut.fn != 0 {
                    swallowFnRelease = true
                    return true
                }
                return shouldSwallow
            }
            return shouldSwallow
        case .held:
            if pressed, heldMode == .dictate {
                for (sc, mode) in [(s.scTranslate, Mode.translate), (s.scAsk, Mode.ask)] where sc.key == nil && sc.mods == new {
                    heldMode = mode
                    combo = true
                    emit(.switchMode(mode))
                    if sc.mods & Shortcut.fn != 0 {
                        swallowFnRelease = true
                        return true
                    }
                    return shouldSwallow
                }
            }
            // 触发键里的任何一个松开，算松手
            if new & heldBase != heldBase {
                let wasFn = heldBase & Shortcut.fn != 0
                if combo || Date().timeIntervalSince(heldSince) < tapThreshold {
                    phase = .handsFree
                    emit(.handsFree)
                } else {
                    phase = .idle
                    emit(.finish)
                }
                return shouldSwallow || (wasFn && isFnKey(keycode))
            }
            return shouldSwallow
        case .handsFree:
            if pressed, s.scDictate.key == nil, new == s.scDictate.mods {
                phase = .idle
                emit(.finish)
                if s.scDictate.mods & Shortcut.fn != 0 {
                    swallowFnRelease = true
                    return true
                }
                return shouldSwallow
            }
            return shouldSwallow
        }
    }

    private func keyDown(_ code: Int) -> Bool {
        if swallowKey == code { return true }  // 被吞键的自动重复

        if let cap = _capture {
            _capture = nil
            capturePeak = 0
            swallowKey = code
            let got = code == 53 ? nil : Shortcut(mods: mods, key: code)
            DispatchQueue.main.async { cap(got) }
            return true
        }

        // Esc 取消
        if code == 53, phase != .idle || _processing {
            phase = .idle
            swallowKey = code
            emit(.cancel(silent: false))
            return true
        }

        func match(_ sc: Shortcut) -> Bool { sc.key == code && sc.mods == mods }

        switch phase {
        case .held:
            if heldMode == .dictate {
                for (sc, mode) in [(s.scAsk, Mode.ask), (s.scTranslate, Mode.translate)] where match(sc) {
                    heldMode = mode
                    combo = true
                    swallowKey = code
                    emit(.switchMode(mode))
                    return true
                }
                // 按住听写键的同时敲了别的键（例如 Fn+方向键），说明不是要听写
                phase = .idle
                swallowFnRelease = false
                emit(.cancel(silent: true))
            }
            return false
        case .handsFree:
            if match(s.scDictate) {
                phase = .idle
                swallowKey = code
                emit(.finish)
                return true
            }
            return false
        case .idle:
            if (code == 36 || code == 76) && mods == 0 {
                DispatchQueue.main.async { [weak self] in self?.onSubmitKey?() }
            }
            if match(s.scPasteLast) {
                swallowKey = code
                emit(.pasteLast)
                return true
            }
            // 用户把功能键改成了「修饰键 + 普通键」：按一下开始，再按听写键结束
            for (sc, mode) in [(s.scTranslate, Mode.translate), (s.scAsk, Mode.ask), (s.scDictate, Mode.dictate)] where match(sc) {
                phase = .handsFree
                swallowKey = code
                emit(.start(mode))
                emit(.handsFree)
                return true
            }
            return false
        }
    }
}
