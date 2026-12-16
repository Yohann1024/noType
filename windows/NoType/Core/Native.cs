using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;

namespace NoType.Core;

public static class Native
{
    /// 我们自己发出的按键带这个标记，键盘监听看到就放过
    public static readonly nuint Tag = 0x4E545950;

    [StructLayout(LayoutKind.Sequential)] public struct KBDLL { public uint vk, scan, flags, time; public nuint extra; }
    [StructLayout(LayoutKind.Sequential)] private struct KEYBDINPUT { public ushort vk, scan; public uint flags, time; public nuint extra; }
    [StructLayout(LayoutKind.Sequential)] private struct MOUSEINPUT { public int dx, dy; public uint data, flags, time; public nuint extra; }
    [StructLayout(LayoutKind.Explicit)] private struct U { [FieldOffset(0)] public MOUSEINPUT m; [FieldOffset(0)] public KEYBDINPUT k; }
    [StructLayout(LayoutKind.Sequential)] private struct INPUT { public uint type; public U u; }
    [StructLayout(LayoutKind.Sequential)] public struct MSG { public nint hwnd; public uint message; public nint w, l; public uint time; public int x, y; }

    public delegate nint HookProc(int code, nint w, nint l);
    [DllImport("user32.dll", SetLastError = true)] public static extern nint SetWindowsHookExW(int id, HookProc fn, nint mod, uint thread);
    [DllImport("user32.dll")] public static extern bool UnhookWindowsHookEx(nint h);
    [DllImport("user32.dll")] public static extern nint CallNextHookEx(nint h, int code, nint w, nint l);
    [DllImport("user32.dll")] public static extern int GetMessageW(out MSG m, nint h, uint a, uint b);
    [DllImport("user32.dll")] public static extern bool PostThreadMessageW(uint thread, uint msg, nint w, nint l);
    [DllImport("kernel32.dll")] public static extern uint GetCurrentThreadId();
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] public static extern nint GetModuleHandleW(string? n);
    [DllImport("user32.dll", SetLastError = true)] private static extern uint SendInput(uint n, INPUT[] i, int size);
    [DllImport("user32.dll")] public static extern short GetAsyncKeyState(int vk);
    [DllImport("user32.dll")] private static extern uint MapVirtualKeyW(uint code, uint type);
    [DllImport("user32.dll")] public static extern nint GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(nint h);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(nint h, out uint pid);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetWindowTextW(nint h, StringBuilder s, int n);
    [DllImport("user32.dll")] private static extern nint GetWindowLongPtrW(nint h, int i);
    [DllImport("user32.dll")] private static extern nint SetWindowLongPtrW(nint h, int i, nint v);
    [DllImport("user32.dll")] public static extern uint GetClipboardSequenceNumber();

    /// 悬浮窗不抢焦点、不进任务栏
    public static void NoActivate(nint h) => SetWindowLongPtrW(h, -20, GetWindowLongPtrW(h, -20) | 0x08000000 | 0x00000080);

    private static INPUT Key(int vk, bool up)
    {
        var ext = vk is 0xA5 or 0xA3 or 0x2E or 0x2D or 0x21 or 0x22 or 0x23 or 0x24 or 0x25 or 0x26 or 0x27 or 0x28 or 0x5B or 0x5C;
        return new INPUT { type = 1, u = new U { k = new KEYBDINPUT { vk = (ushort)vk, scan = (ushort)MapVirtualKeyW((uint)vk, 0), flags = (up ? 2u : 0) | (ext ? 1u : 0), extra = Tag } } };
    }
    public static bool Send(params (int vk, bool up)[] keys)
    {
        var a = keys.Select(k => Key(k.vk, k.up)).ToArray();
        return SendInput((uint)a.Length, a, Marshal.SizeOf<INPUT>()) == a.Length;
    }
    /// 先松开还按着的修饰键，再发 Ctrl+某键
    public static bool Ctrl(int vk)
    {
        var l = new List<(int, bool)>();
        foreach (var m in new[] { 0xA0, 0xA1, 0xA4, 0xA5, 0x5B, 0x5C }) if (GetAsyncKeyState(m) < 0) l.Add((m, true));
        l.AddRange([(0xA2, false), (vk, false), (vk, true), (0xA2, true)]);
        return Send(l.ToArray());
    }

    public static (nint hwnd, string app, string title, int pid) Front()
    {
        var h = GetForegroundWindow();
        GetWindowThreadProcessId(h, out var pid);
        var sb = new StringBuilder(300); GetWindowTextW(h, sb, 300);
        var app = "";
        try { using var p = Process.GetProcessById((int)pid); app = p.ProcessName; } catch { }
        return (h, app, sb.ToString(), (int)pid);
    }
}
