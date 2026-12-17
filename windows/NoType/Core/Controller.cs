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
    private Task<string?>? _screen;                        // 说话时在后台读，说完正好用
    private (Mode mode, bool free)? _queued;               // 上一句还在整理时又按了说话键
    private readonly DispatcherTimer _early = new() { Interval = TimeSpan.FromMilliseconds(200) };
    private readonly List<Task<LocalAsr.Heard>> _parts = [];
    private int _cut;
    public bool Busy => _state != State.Idle;

    public Controller(Dispatcher ui)
    {
        _ui = ui;
        Keys = new Hotkeys(ui);
        Keys.Start += m => Start(m);
        Keys.Switch += m =>
        {
            if (_state == State.Processing && _queued is { } w) { _queued = (m, w.free); return; }
            if (_state != State.Recording) return;
            _mode = m; Overlay.Recording(m, false);
            if (m == Mode.Ask) _selection = TextIO.Selected();
        };
        Keys.HandsFree += () => { if (_state == State.Processing && _queued is { } w) _queued = (w.mode, true); if (_state == State.Recording) Overlay.Recording(_mode, true); };
        Keys.Finish += () => { if (_state == State.Processing) _queued = null; else _ = Finish(true); };
        Keys.Cancel += silent => { if (_state == State.Processing && _queued is not null && silent) { _queued = null; return; } Cancel(silent); };
        Keys.PasteLast += () => _ = PasteLast();
        Overlay.CancelClicked += () => Cancel(false);
        Overlay.FinishClicked += () => _ = Finish();
        _rec.Level += v => ui.BeginInvoke(() => Overlay.Level(v));
        _limit.Tick += (_, _) => { if (_state == State.Recording && _rec.Seconds > 720) _ = Finish(); };
        _early.Tick += (_, _) => Early();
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
        if (_state == State.Processing) { _queued = (m, false); return; }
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
        _screen = Store.Settings.UseContext ? TextIO.Visible(_target.hwnd) : null;
        _parts.Clear(); _cut = 0; if (Store.Settings.Engine == Engine.Local && LocalAsr.Ready) _early.Start();
        Ai.Prewarm(Store.Settings);
        if (Store.Settings.MuteBackground)
            _ = Task.Delay(420).ContinueWith(_ => _ui.BeginInvoke(() => { if (_state == State.Recording) Speaker.Mute(); }));
    }

    /// 说话中途每遇到停顿，就把前面那截先识别掉，松手时只剩最后一小段
    private void Early()
    {
        if (_state != State.Recording) { _early.Stop(); return; }
        if (_rec.PauseCut(_cut, 20) is not { } at) return;
        _parts.Add(Listen(_rec.Slice(_cut, at), CancellationToken.None)); _cut = at;
    }

    private async Task<LocalAsr.Heard> Listen(byte[] pcm, CancellationToken ct)
    {
        var s = Store.Settings;
        if (s.Engine == Engine.Cloud) return new(await Ai.CohereTranscribe(Recorder.Wav(pcm), s, ct), []);
        var screen = _screen is { IsCompletedSuccessfully: true } t ? t.Result ?? "" : "";
        return await LocalAsr.Listen(Recorder.Floats(pcm), s.Language, s.Clean, Store.Dictionary.ToList(), screen, ct);
    }

    /// 把边说边识别好的几截和最后一截拼起来；中间出过错就整段重来
    private async Task<LocalAsr.Heard> Gather(byte[] pcm, List<Task<LocalAsr.Heard>> parts, int cut, CancellationToken ct)
    {
        if (parts.Count > 0)
        {
            try
            {
                var text = ""; var unsure = new List<Hint>();
                foreach (var p in parts)
                {
                    var h = await p.WaitAsync(ct);
                    // 停顿处模型总爱加句号，其实话还没说完；换成逗号，断句交给整理
                    text += System.Text.RegularExpressions.Regex.Replace(h.Text.Trim(), "[。.]$", ","); unsure.AddRange(h.Unsure);
                }
                if (pcm.Length - cut > 9600) { var h = await Listen(pcm[cut..], ct); text += h.Text; unsure.AddRange(h.Unsure); }
                if (text.Trim().Length > 0) return new(text, unsure);
            }
            catch (Exception e) when (e is not OperationCanceledException) { App.Log(e); }
        }
        return await Listen(pcm, ct);
    }

    /// fromKeys：按键那边已经自己归位，这时再归位会把用户紧接着按的下一次冲掉
    public async Task Finish(bool fromKeys = false)
    {
        if (_state != State.Recording) return;
        if (!fromKeys) Keys.Reset();
        _limit.Stop(); _early.Stop();
        var parts = _parts.ToList(); var cut = _cut;
        var (pcm, sec, peak) = _rec.Stop();
        Speaker.Restore();
        if (sec < 0.4 || peak < 0.0015) { _state = State.Idle; if (sec < 0.4) Overlay.Hide(); else Overlay.Message("没听到声音，看一下麦克风", true, 3); return; }
        Sounds.Stop();
        _state = State.Processing; Keys.Processing = true;
        Overlay.Thinking(_mode);
        var work = _work = new CancellationTokenSource();
        try { await Process(pcm, parts, cut, sec, _mode, _target, _selection, work.Token); }
        catch (OperationCanceledException) { }
        finally { if (_work == work) { _state = State.Idle; Keys.Processing = false; Next(); } }
    }

    /// 整理期间按过说话键：整理完马上开始录
    private async void Next()
    {
        if (_queued is null) return;
        await Task.Delay(300);
        if (_state != State.Idle || _queued is not { } q) return;
        _queued = null; Start(q.mode);
        if (q.free && _state == State.Recording) Overlay.Recording(_mode, true);
    }

    private async Task Process(byte[] pcm, List<Task<LocalAsr.Heard>> parts, int cut, double sec, Mode mode, (nint hwnd, string app, string title, int pid) at, Task<string>? selection, CancellationToken ct)
    {
        var s = Store.Settings;
        var item = new HistoryItem { Mode = mode, App = at.app, Seconds = Math.Round(sec, 1), Audio = $"{DateTimeOffset.Now.ToUnixTimeMilliseconds()}.wav" };
        // 先把录音存下来，后面哪一步失败都能重试
        try { await File.WriteAllBytesAsync(Path.Combine(Store.Recordings, item.Audio), Recorder.Wav(pcm), ct); } catch (IOException) { item.Audio = null; }
        try
        {
            if (s.Engine == Engine.Local && !LocalAsr.Ready) Overlay.Message("识别模型还在准备，好了就出字", false, 600);
            var heard = await Gather(pcm, parts, cut, ct); var raw = heard.Text;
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
            var r = await Pipeline.Produce(raw, mode, at.app, at.title, sel, clip, s, Store.Dictionary.ToList(), Store.Snippets.ToList(), ct, heard.Unsure, _screen is { IsCompletedSuccessfully: true } seen ? seen.Result ?? "" : "");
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

    public static async Task Retry(HistoryItem h)
    {
        if (h.Audio is null) return;
        var path = Path.Combine(Store.Recordings, h.Audio);
        if (!File.Exists(path)) throw new UserError("录音文件不在了");
        var s = Store.Settings; var pcm = Recorder.ReadPcm(path); var words = Store.Dictionary.ToList();
        var heard = s.Engine == Engine.Cloud ? new LocalAsr.Heard(await Ai.CohereTranscribe(Recorder.Wav(pcm), s, CancellationToken.None), []) : await LocalAsr.Listen(Recorder.Floats(pcm), s.Language, s.Clean, words, "", CancellationToken.None);
        h.Raw = heard.Text;
        var r = await Pipeline.Produce(h.Raw, h.Mode, h.App, "", "", "", s, words, Store.Snippets.ToList(), default, heard.Unsure);
        h.Text = r.Text; h.Corrected = null;
        Store.SaveHistory();
    }

    public void Cancel(bool silent)
    {
        _queued = null; Keys.Reset(); _limit.Stop(); _early.Stop(); _parts.Clear();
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
