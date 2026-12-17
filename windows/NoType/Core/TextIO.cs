using System.Windows;
using System.Windows.Automation;
using System.Windows.Automation.Text;

namespace NoType.Core;

/// <summary>往别的程序里打字、读选中的文字。全部在界面线程调用</summary>
public static class TextIO
{
    private static async Task<bool> Retry(Action a)
    {
        // 剪贴板经常被别的程序占着
        for (var i = 0; i < 12; i++)
        {
            try { a(); return true; } catch (System.Runtime.InteropServices.COMException) { await Task.Delay(25); }
        }
        return false;
    }

    /// 剪贴板 + Ctrl+V，完了把原来的内容还回去。返回 null 表示成功，否则是给用户的提示
    public static async Task<string?> Insert(string text, nint target)
    {
        if (text.Length == 0) return null;
        DataObject? old = null;
        await Retry(() =>
        {
            old = null;
            var d = Clipboard.GetDataObject();
            if (d is null) return;
            var o = new DataObject(); var any = false;
            foreach (var f in new[] { DataFormats.UnicodeText, DataFormats.Rtf, DataFormats.Html, DataFormats.FileDrop, DataFormats.Bitmap })
            {
                try { if (d.GetDataPresent(f) && d.GetData(f) is { } v) { o.SetData(f, v); any = true; } } catch { }
            }
            if (any) old = o;
        });
        var mine = new DataObject();
        mine.SetText(text.Replace("\r\n", "\n").Replace("\n", "\r\n"), TextDataFormat.UnicodeText);
        // 不进剪贴板历史，也不同步到别的设备
        mine.SetData("ExcludeClipboardContentFromMonitorProcessing", new System.IO.MemoryStream(new byte[4]));
        mine.SetData("CanIncludeInClipboardHistory", new System.IO.MemoryStream(new byte[4]));
        mine.SetData("CanUploadToCloudClipboard", new System.IO.MemoryStream(new byte[4]));
        if (!await Retry(() => Clipboard.SetDataObject(mine, true))) return "剪贴板被别的程序占着，没打进去。历史里可以复制";
        var seq = Native.GetClipboardSequenceNumber();
        if (target != 0 && Native.GetForegroundWindow() != target) { Native.SetForegroundWindow(target); await Task.Delay(120); }
        await Task.Delay(40);
        if (!Native.Ctrl(0x56)) return "这个窗口不让自动输入，文字已复制，按 Ctrl+V 粘贴";
        _ = Application.Current.Dispatcher.InvokeAsync(async () =>
        {
            await Task.Delay(900);
            if (Native.GetClipboardSequenceNumber() != seq) return;   // 这期间用户自己复制了东西
            await Retry(() => { if (old is null) Clipboard.Clear(); else Clipboard.SetDataObject(old, true); });
        });
        return null;
    }

    public static void Enter() => Native.Send((0x0D, false), (0x0D, true));

    public static Task<bool> Copy(string t) => Retry(() => Clipboard.SetDataObject(t, true));

    public static string ClipboardText()
    {
        try { var t = Clipboard.ContainsText() ? Clipboard.GetText().Trim() : ""; return t.Length > 10000 || LooksSecret(t) ? "" : t[..Math.Min(t.Length, 2400)]; }
        catch { return ""; }
    }
    private static bool LooksSecret(string t) => new[] { "sk-", "ghp_", "gho_", "xoxb-", "AIza", "-----BEGIN ", "eyJ" }.Any(t.StartsWith)
        || (t.Length >= 32 && !t.Any(char.IsWhiteSpace) && t.All(char.IsAscii));

    /// 读界面元素可能卡住，最多等这么久
    private static async Task<T?> Uia<T>(Func<T?> f, int ms = 500)
    {
        var t = Task.Run(() => { try { return f(); } catch { return default; } });
        return await Task.WhenAny(t, Task.Delay(ms)) == t ? await t : default;
    }

    public static async Task<string> Selected()
    {
        var s = await Uia(() =>
        {
            var e = AutomationElement.FocusedElement;
            if (!e.TryGetCurrentPattern(TextPattern.Pattern, out var p)) return null;
            return string.Concat(((TextPattern)p).GetSelection().Select(r => r.GetText(8000)));
        });
        if (s is not null) return s;
        // 读不到的程序用 Ctrl+C 兜底，然后恢复剪贴板
        string? old = null; try { if (Clipboard.ContainsText()) old = Clipboard.GetText(); } catch { }
        var seq = Native.GetClipboardSequenceNumber();
        Native.Ctrl(0x43);
        for (var i = 0; i < 10 && Native.GetClipboardSequenceNumber() == seq; i++) await Task.Delay(30);
        if (Native.GetClipboardSequenceNumber() == seq) return "";
        var got = ""; await Retry(() => got = Clipboard.ContainsText() ? Clipboard.GetText() : "");
        if (old is not null) await Copy(old);
        return got;
    }

    /// 当前输入框和它的全部文字
    public static Task<(AutomationElement box, string text)?> Focused() => Uia<(AutomationElement, string)?>(() =>
    {
        var e = AutomationElement.FocusedElement;
        return ReadBox(e) is { } t ? (e, t) : null;
    });

    public static Task<string?> Read(AutomationElement e) => Uia(() => ReadBox(e));

    /// 当前窗口里看得见的文字。只留在内存里给本机挑词，不保存、不发送；读太久就停
    public static Task<string?> Visible(nint hwnd, int maxChars = 8000) => Uia<string>(() =>
    {
        var stop = Environment.TickCount64 + 900; var o = new System.Text.StringBuilder();
        var cache = new CacheRequest { TreeScope = TreeScope.Element }; cache.Add(AutomationElement.NameProperty); cache.Add(AutomationElement.IsPasswordProperty); cache.Add(AutomationElement.IsOffscreenProperty);
        using (cache.Activate())
        {
            var q = new Queue<AutomationElement>(); q.Enqueue(AutomationElement.FromHandle(hwnd)); var walk = TreeWalker.ControlViewWalker; var n = 0;
            while (q.Count > 0 && n++ < 3000 && o.Length < maxChars && Environment.TickCount64 < stop)
            {
                var e = q.Dequeue();
                for (var c = walk.GetFirstChild(e, cache); c is not null && Environment.TickCount64 < stop; c = walk.GetNextSibling(c, cache))
                {
                    if (c.Cached.IsPassword || c.Cached.IsOffscreen) continue;
                    if (c.Cached.Name is { Length: >= 2 } t) o.Append(t.Length > 1500 ? t[..1500] : t).Append('\n');
                    q.Enqueue(c);
                }
            }
        }
        return o.ToString();
    }, 1500);

    private static string? ReadBox(AutomationElement e)
    {
        if (e.Current.IsPassword) return null;
        if (e.TryGetCurrentPattern(ValuePattern.Pattern, out var v) && ((ValuePattern)v).Current.Value is { Length: > 0 } s) return s.Length > 20000 ? null : s;
        if (e.TryGetCurrentPattern(TextPattern.Pattern, out var p)) return ((TextPattern)p).DocumentRange.GetText(20000);
        return null;
    }
}

/// <summary>出字后看用户有没有改：改了就拿去学</summary>
public static class CorrectionWatch
{
    private static int _turn;

    public static void Stop() => _turn++;

    public static async void Track(HistoryItem item, string inserted)
    {
        var turn = ++_turn;
        if (!Store.Settings.AutoLearn || inserted.Trim().Length == 0 || inserted.Length > 1500) return;
        (AutomationElement box, string text)? f = null; var at = -1; var want = Flat(inserted.Trim());
        for (var i = 0; i < 3 && at < 0; i++)
        {
            await Task.Delay(600);
            if (turn != _turn) return;
            f = await TextIO.Focused();
            at = f is null ? -1 : Flat(f.Value.text).LastIndexOf(want, StringComparison.Ordinal);
        }
        if (f is null || at < 0) return;
        var baseText = Flat(f.Value.text);
        var before = baseText[Math.Max(0, at - 20)..at]; var end = at + want.Length; var after = baseText[end..Math.Min(baseText.Length, end + 20)];
        string last = baseText; DateTime? edited = null; var until = DateTime.Now.AddSeconds(90);
        while (DateTime.Now < until)
        {
            await Task.Delay(500);
            var now = await TextIO.Read(f.Value.box);
            if (now is null || now.Trim().Length == 0 || turn != _turn) break;   // 发出去了、关了、开始说下一句了：用最后看到的
            now = Flat(now);
            if (now != last) { last = now; edited = DateTime.Now; continue; }
            if (edited is { } t && DateTime.Now - t > TimeSpan.FromSeconds(2)) break;
        }
        if (edited is null || Span(last, before, after) is not { } changed) return;
        changed = changed.Trim();
        if (changed.Length == 0 || changed == want || changed.StartsWith(want) || changed.Length > want.Length * 2 + 10 || changed.Length * 2 < want.Length) return;
        if (changed.Distinct().Intersect(want.Distinct()).Count() * 2 < want.Distinct().Count()) return;   // 整句重写，不算改错字
        await Learning.Correct(item, want, changed);
    }

    private static string Flat(string s) => s.Replace("\r\n", "\n").Replace('\r', '\n');

    internal static string? Span(string full, string before, string after)
    {
        int a = 0, b = full.Length;
        if (before.Length > 0) { var i = full.IndexOf(before, StringComparison.Ordinal); if (i < 0) return null; a = i + before.Length; }
        if (after.Length > 0) { var i = full.LastIndexOf(after, StringComparison.Ordinal); if (i < a) return null; b = i; }
        return full[a..b];
    }
}
