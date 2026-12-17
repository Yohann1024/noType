using System.Runtime.InteropServices;
using System.Windows.Threading;

namespace NoType.Core;

/// <summary>
/// 全局快捷键，规则与 Typeless 的 Windows 版一致（默认右 Alt）：
/// 按住说、松开结束；轻点进免提，再点结束；说话键+空格 随便问；说话键+右 Shift 翻译；Esc 取消；Ctrl+Alt+V 重贴上一条。
/// 监听跑在单独的线程，界面再忙也不会拖慢打字。
/// </summary>
public sealed class Hotkeys : IDisposable
{
    public event Action<Mode>? Start, Switch;
    public event Action? HandsFree, Finish, PasteLast;
    public event Action<bool>? Cancel;                    // true = 安静取消
    public volatile bool Processing;

    private enum Phase { Idle, Held, Free }
    private volatile Phase _phase = Phase.Idle;
    private bool _combo, _passed, _talkDown;
    private long _since;
    private Mode _mode;
    private readonly HashSet<uint> _swallow = [];
    private readonly Dispatcher _ui;
    private readonly Native.HookProc _proc;
    private nint _hook;
    private uint _thread;
    private const int TapMs = 350;

    public Hotkeys(Dispatcher ui) { _ui = ui; _proc = Callback; }
    public bool Running => _hook != 0;

    public bool Install()
    {
        using var ok = new ManualResetEventSlim();
        new Thread(() =>
        {
            _thread = Native.GetCurrentThreadId();
            _hook = Native.SetWindowsHookExW(13, _proc, Native.GetModuleHandleW(null), 0);
            ok.Set();
            while (Native.GetMessageW(out _, 0, 0, 0) > 0) { }
            if (_hook != 0) Native.UnhookWindowsHookEx(_hook);
        }) { IsBackground = true, Priority = ThreadPriority.Highest, Name = "keyboard" }.Start();
        ok.Wait(3000);
        return Running;
    }

    public void Reset() { _phase = Phase.Idle; _combo = false; }

    private static uint TalkVk => Store.Settings.TalkKey switch { "RCtrl" => 0xA3, "F8" => 0x77, "F9" => 0x78, _ => 0xA5 };

    private nint Callback(int code, nint w, nint l)
    {
        if (code >= 0)
        {
            var k = Marshal.PtrToStructure<Native.KBDLL>(l);
            if (k.extra != Native.Tag && Handle(k.vk, k.scan, w is 0x100 or 0x104)) return 1;
        }
        return Native.CallNextHookEx(_hook, code, w, l);
    }

    private void Fire(Action? a) { if (a is not null) _ui.BeginInvoke(DispatcherPriority.Send, a); }

    /// <returns>true 表示吞掉这个键</returns>
    internal bool Handle(uint vk, uint scan, bool down)
    {
        var talk = TalkVk;
        // 有些键盘布局按右 Alt 会先冒出一个假的左 Ctrl
        if (talk == 0xA5 && vk == 0xA2 && scan == 0x21D) return true;

        if (vk == talk)
        {
            if (!down)
            {
                _talkDown = false;
                if (_passed) { _passed = false; Native.Send(((int)talk, true)); return true; }
                if (_phase == Phase.Held)
                {
                    if (_combo || Environment.TickCount64 - _since < TapMs) { _phase = Phase.Free; Fire(HandsFree); }
                    else { _phase = Phase.Idle; Fire(Finish); }
                }
                return true;
            }
            if (_talkDown) return true;                    // 按住时系统会一直重复
            _talkDown = true;
            if (_phase == Phase.Free) { _phase = Phase.Idle; Fire(Finish); return true; }
            if (_phase == Phase.Idle)                      // 上一句还在整理也收，由 Controller 排队
            {
                _phase = Phase.Held; _since = Environment.TickCount64; _mode = Mode.Dictate; _combo = false;
                Fire(() => Start?.Invoke(Mode.Dictate));
            }
            return true;
        }

        if (!down) return _swallow.Remove(vk);
        if (_swallow.Contains(vk)) return true;

        if (vk == 0x1B && (_phase != Phase.Idle || Processing))
        {
            _phase = Phase.Idle; _swallow.Add(vk);
            Fire(() => Cancel?.Invoke(false));
            return true;
        }
        if (_phase == Phase.Held && _mode == Mode.Dictate && _talkDown)
        {
            Mode? m = vk == 0x20 ? Mode.Ask : vk is 0xA0 or 0xA1 ? Mode.Translate : null;
            if (m is { } next)
            {
                _mode = next; _combo = true; _swallow.Add(vk);
                Fire(() => Switch?.Invoke(next));
                return true;
            }
            // 按着说话键又敲了别的键，说明是在用普通的 Alt 组合键：取消录音，把按键原样补给系统
            _phase = Phase.Idle; _passed = true;
            Fire(() => Cancel?.Invoke(true));
            Native.Send(((int)talk, false), ((int)vk, false));
            return true;
        }
        if (vk == 0x56 && _phase == Phase.Idle && Native.GetAsyncKeyState(0x11) < 0 && Native.GetAsyncKeyState(0x12) < 0)
        {
            _swallow.Add(vk); Fire(PasteLast);
            return true;
        }
        return false;
    }

    public void Dispose() { if (_thread != 0) Native.PostThreadMessageW(_thread, 0x12, 0, 0); }
}
