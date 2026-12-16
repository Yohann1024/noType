using System.Diagnostics;
using System.IO;
using System.Windows.Threading;
using NoType.UI;

namespace NoType.Core;

/// <summary>一次说话的全过程：录音 → 识别 → 整理 → 打进原来的窗口</summary>
public sealed class Controller : IDisposable
{
    private enum State { Idle, Recording, Processing }
    private State _state = State.Idle;
    public Hotkeys Keys { get; }
    public Overlay Overlay { get; } = new();
    private readonly Recorder _rec = new();
    private readonly Dispatcher _ui;
    private readonly DispatcherTimer _limit = new() { Interval = TimeSpan.FromSeconds(1) };
    private readonly Queue<LearnedNotice> _learned = new();
    private Mode _mode;
    private (nint hwnd, string app, string title, int pid) _target;
    private Task<string>? _selection;
    private CancellationTokenSource? _work;
    public bool Busy => _state != State.Idle;

    public Controller(Dispatcher ui)
    {
        _ui = ui;
        Keys = new Hotkeys(ui);
        Keys.Start += m => Start(m);
        Keys.Switch += m =>
        {
            if (_state != State.Recording) return;
            _mode = m; Overlay.Recording(m, false);
            if (m == Mode.Ask) _selection = TextIO.Selected();
        };
        Keys.HandsFree += () => { if (_state == State.Recording) Overlay.Recording(_mode, true); };
        Keys.Finish += () => _ = Finish();
        Keys.Cancel += Cancel;
        Keys.PasteLast += () => _ = PasteLast();
        Overlay.CancelClicked += () => Cancel(false);
        Overlay.FinishClicked += () => _ = Finish();
        _rec.Level += v => ui.BeginInvoke(() => Overlay.Level(v));
        _limit.Tick += (_, _) => { if (_state == State.Recording && _rec.Seconds > 720) _ = Finish(); };
        Learning.Learned += n => ui.BeginInvoke(() => { _learned.Enqueue(n); ShowLearned(); });
    }

    /// 正在说话时先排队，空下来再弹，不会丢
    private async void ShowLearned()
    {
        while (_learned.Count > 0)
        {
            while (_state != State.Idle || Overlay.Showing) await Task.Delay(500);
            if (_learned.TryDequeue(out var n)) Overlay.Learned(n);
        }
    }

    public void Start(Mode m)
    {
        if (_state != State.Idle) return;
        CorrectionWatch.Stop();
        Speaker.Restore();
        _mode = m;
        _target = Native.Front();
        _selection = m == Mode.Ask ? TextIO.Selected() : null;
        try { _rec.Start(Store.Settings.Microphone); }
        catch (UserError e) { Keys.Reset(); Overlay.Message(e.Message, true, 4); return; }
        _state = State.Recording;
        Sounds.Start();
        Overlay.Recording(m, false);
        _limit.Start();
        Ai.Prewarm(Store.Settings);
        if (Store.Settings.MuteBackground)
            _ = Task.Delay(420).ContinueWith(_ => _ui.BeginInvoke(() => { if (_state == State.Recording) Speaker.Mute(); }));
    }

    public async Task Finish()
    {
        if (_state != State.Recording) return;
        Keys.Reset(); _limit.Stop();
        var (pcm, sec, peak) = _rec.Stop();
        Speaker.Restore();
        if (sec < 0.4 || peak < 0.0015) { _state = State.Idle; if (sec < 0.4) Overlay.Hide(); else Overlay.Message("没听到声音，看一下麦克风", true, 3); return; }
        Sounds.Stop();
        _state = State.Processing; Keys.Processing = true;
        Overlay.Thinking(_mode);
        var work = _work = new CancellationTokenSource();
        try { await Process(pcm, sec, _mode, _target, _selection, work.Token); }
        catch (OperationCanceledException) { }
        finally { if (_work == work) { _state = State.Idle; Keys.Processing = false; } }
    }

    private async Task Process(byte[] pcm, double sec, Mode mode, (nint hwnd, string app, string title, int pid) at, Task<string>? selection, CancellationToken ct)
    {
        var s = Store.Settings;
        var item = new HistoryItem { Mode = mode, App = at.app, Seconds = Math.Round(sec, 1), Audio = $"{DateTimeOffset.Now.ToUnixTimeMilliseconds()}.wav" };
        // 先把录音存下来，后面哪一步失败都能重试
        try { await File.WriteAllBytesAsync(Path.Combine(Store.Recordings, item.Audio), Recorder.Wav(pcm), ct); } catch (IOException) { item.Audio = null; }
        try
        {
            if (s.Engine == Engine.Local && !LocalAsr.Ready) Overlay.Message("识别模型还在准备，好了就出字", false, 600);
            var raw = await Recognize(pcm, ct);
            var enter = mode == Mode.Dictate ? Pipeline.TrailingEnter(raw) : null;
            if (enter is not null) raw = enter;
            if (raw.Trim().Length == 0)
            {
                Drop(item);
                if (enter is not null) { Overlay.Hide(); TextIO.Enter(); } else Overlay.Message("没听清，再说一次", true, 3);
                return;
            }
            item.Raw = raw;
            Overlay.Thinking(mode);
            var sel = selection is null ? "" : await selection;
            var clip = mode == Mode.Ask && sel.Trim().Length == 0 ? TextIO.ClipboardText() : "";
            var r = await Pipeline.Produce(raw, mode, at.app, at.title, sel, clip, s, Store.Dictionary.ToList(), Store.Snippets.ToList(), ct);
            ct.ThrowIfCancellationRequested();
            item.Text = r.Text;
            switch (r.Kind)
            {
                case Kind.Cancelled: Drop(item); Overlay.Message("已撤回整句", false, 1.5); return;
                case Kind.Answer: Overlay.Hide(); new AnswerWindow(raw, r.Text, at.hwnd).Show(); break;
                case Kind.Search:
                    Overlay.Hide();
                    Open("https://www.google.com/search?q=" + Uri.EscapeDataString(r.Text)); break;
                default:
                    Overlay.Hide();
                    var note = await TextIO.Insert(r.Text, at.hwnd) ?? r.Warning;
                    if (note is not null) Overlay.Message(note, true, 4);
                    break;
            }
            Store.AddHistory(item);
            if (r.Kind == Kind.Insert)
            {
                if (enter is not null) { await Task.Delay(350, CancellationToken.None); TextIO.Enter(); }
                else if (mode == Mode.Dictate) CorrectionWatch.Track(item, r.Text);
            }
        }
        catch (UserError e)
        {
            if (ct.IsCancellationRequested) return;
            Store.AddHistory(item);
            Overlay.Message(e.Message + (item.Audio is null ? "" : "。录音已留着，可以在历史里重试"), true, 5);
        }
    }

    private static void Drop(HistoryItem i) { if (i.Audio is not null) try { File.Delete(Path.Combine(Store.Recordings, i.Audio)); } catch { } }

    private static Task<string> Recognize(byte[] pcm, CancellationToken ct)
    {
        var s = Store.Settings;
        return s.Engine == Engine.Cloud ? Ai.CohereTranscribe(Recorder.Wav(pcm), s, ct) : LocalAsr.Transcribe(Recorder.Floats(pcm), s.Language, s.Clean, ct);
    }

    public static async Task Retry(HistoryItem h)
    {
        if (h.Audio is null) return;
        var path = Path.Combine(Store.Recordings, h.Audio);
        if (!File.Exists(path)) throw new UserError("录音文件不在了");
        h.Raw = await Recognize(Recorder.ReadPcm(path), CancellationToken.None);
        var r = await Pipeline.Produce(h.Raw, h.Mode, h.App, "", "", "", Store.Settings, Store.Dictionary.ToList(), Store.Snippets.ToList());
        h.Text = r.Text; h.Corrected = null;
        Store.SaveHistory();
    }

    public void Cancel(bool silent)
    {
        Keys.Reset(); _limit.Stop();
        if (_state == State.Idle) return;
        if (_state == State.Recording) { _rec.Stop(); Speaker.Restore(); }
        _work?.Cancel(); _work = null;
        _state = State.Idle; Keys.Processing = false;
        if (silent) Overlay.Hide(); else { Sounds.Cancel(); Overlay.Message("已取消", false, 1); }
    }

    public async Task PasteLast()
    {
        var t = Store.LastText.Length > 0 ? Store.LastText : Store.History.FirstOrDefault(h => h.Text.Length > 0)?.Shown ?? "";
        if (t.Length == 0) { Overlay.Message("还没有可粘贴的内容", true, 1.5); return; }
        if (await TextIO.Insert(t, 0) is { } note) Overlay.Message(note, true, 4);
    }

    public static void Open(string url) { try { System.Diagnostics.Process.Start(new ProcessStartInfo(url) { UseShellExecute = true }); } catch { } }

    public void Dispose() { Cancel(true); Speaker.Restore(); Keys.Dispose(); }
}
