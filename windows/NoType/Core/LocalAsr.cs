using System.Formats.Tar;
using System.IO;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Security.Cryptography;
using ICSharpCode.SharpZipLib.BZip2;

namespace NoType.Core;

/// <summary>本机识别：管模型的下载、校验、加载</summary>
public static class LocalAsr
{
    private const string Name = "sherpa-onnx-cohere-transcribe-2.0-nano-int8";
    private const string Link = "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/" + Name + ".tar.bz2";
    private const string Sha = "9ebcb7a6e2717f685111d515e39e872bc54e9c2bd45c2b16a52e8b619b9cafb3";
    private static readonly string[] Files = ["cohere-encoder.int8.onnx", "cohere-decoder.int8.onnx", "tokens.txt"];
    internal static string Dir => Path.Combine(Store.Models, Name);

    private static CohereModel? _model;
    private static Task? _prepare;
    private static readonly SemaphoreSlim Gate = new(1, 1);

    public static string Status { get; private set; } = "";
    public static double Progress { get; private set; } = -1;   // 0~1，-1 表示没有进度
    public static string Error { get; private set; } = "";
    public static bool Ready => _model is not null;
    public static bool Downloaded => Files.All(f => File.Exists(Path.Combine(Dir, f)));
    public static event Action? Changed;

    private static void Set(string s, double p = -1) { Status = s; Progress = p; Changed?.Invoke(); }

    /// 下载（如果需要）并加载。重复调用共用同一次
    public static Task Prepare()
    {
        if (Ready) return Task.CompletedTask;
        if (_prepare is { IsCompleted: false }) return _prepare;
        Error = "";
        return _prepare = Task.Run(async () =>
        {
            try
            {
                if (!Downloaded) await Download();
                Set("正在加载识别模型…");
                _model = new CohereModel(Dir);
                _model.Transcribe(new float[8000]);      // 先跑一次，第一句就不会慢
                Set("本机识别已就绪");
            }
            catch (Exception e)
            {
                Error = e is UserError ? e.Message : "识别模型没准备好：" + e.Message;
                Set(Error);
                throw new UserError(Error);
            }
        });
    }

    public sealed record Heard(string Text, List<Hint> Unsure);

    /// 识别后再核对一遍：读音像常用词、词典或屏幕上文字的地方，让模型对着同一段录音判断哪个更像
    public static async Task<Heard> Listen(float[] samples, string lang, bool clean, IReadOnlyList<DictWord> words, string screen, CancellationToken ct)
    {
        await Prepare().WaitAsync(ct);
        await Gate.WaitAsync(ct);
        try
        {
            return await Task.Run(() =>
            {
                var raw = _model!.Transcribe(samples, lang == "auto" ? "zh" : lang, clean, ct);
                if (raw.Trim().Length == 0 || lang is not ("zh" or "auto")) return new Heard(raw, []);
                try
                {
                    var habits = Habits.Counts; var hints = HabitWords.Hints(raw, habits, words, screen);
                    if (hints.Count == 0) return new Heard(raw, []);
                    var (text, unsure) = HabitWords.Settle(raw, hints, _model.Score(hints), habits, words);
                    return new Heard(text, unsure);
                }
                catch (Exception e) when (e is not OperationCanceledException) { NoType.App.Log(e); return new Heard(raw, []); }   // 核对出错不影响出字
            }, ct);
        }
        finally { Gate.Release(); }
    }

    public static async Task<string> Transcribe(float[] samples, string lang, bool clean, CancellationToken ct)
    {
        await Prepare().WaitAsync(ct);
        await Gate.WaitAsync(ct);
        try { return await Task.Run(() => _model!.Transcribe(samples, lang == "auto" ? "zh" : lang, clean, ct), ct); }
        finally { Gate.Release(); }
    }

    private static async Task Download()
    {
        Directory.CreateDirectory(Store.Models);
        var part = Path.Combine(Store.Models, Name + ".tar.bz2.part");
        var mirror = Store.Settings.ModelMirror.Trim();
        var url = mirror.Length == 0 ? Link : mirror.TrimEnd('/') + "/" + Link;
        using var http = new HttpClient { Timeout = Timeout.InfiniteTimeSpan };
        for (var tries = 0; ; tries++)
        {
            try
            {
                // 断了接着下
                var have = File.Exists(part) ? new FileInfo(part).Length : 0;
                using var q = new HttpRequestMessage(HttpMethod.Get, url);
                if (have > 0) q.Headers.Range = new RangeHeaderValue(have, null);
                using var r = await http.SendAsync(q, HttpCompletionOption.ResponseHeadersRead);
                if (r.StatusCode != System.Net.HttpStatusCode.RequestedRangeNotSatisfiable)
                {
                    r.EnsureSuccessStatusCode();
                    var resume = r.StatusCode == System.Net.HttpStatusCode.PartialContent;
                    if (!resume) have = 0;
                    var total = have + (r.Content.Headers.ContentLength ?? 515_000_000);
                    await using var net = await r.Content.ReadAsStreamAsync();
                    await using var f = new FileStream(part, resume ? FileMode.Append : FileMode.Create);
                    var buf = new byte[1 << 17]; var last = 0L;
                    while (true)
                    {
                        using var idle = new CancellationTokenSource(30_000);
                        var n = await net.ReadAsync(buf, idle.Token);
                        if (n == 0) break;
                        await f.WriteAsync(buf.AsMemory(0, n)); have += n;
                        if (have - last > 2_000_000) { last = have; Set($"正在下载识别模型 {have / 1_000_000} / {total / 1_000_000} MB", (double)have / total); }
                    }
                    if (have < total && r.Content.Headers.ContentLength is not null) throw new IOException("下载中断");
                }
                break;
            }
            catch (Exception e) when (e is HttpRequestException or IOException or OperationCanceledException)
            {
                if (tries >= 5) throw new UserError("模型下载失败，检查能否访问 GitHub，或在设置里填下载镜像");
                Set("网络断了，正在重试…");
                await Task.Delay(2000 * (tries + 1));
            }
        }
        Set("正在校验…");
        string sum;
        await using (var f = File.OpenRead(part)) sum = Convert.ToHexString(await SHA256.HashDataAsync(f)).ToLowerInvariant();
        if (sum != Sha) { File.Delete(part); throw new UserError("下载的模型不完整，请重试"); }

        // 解到临时目录，全部成功再改名，避免留下半个模型
        var tmp = Dir + ".tmp";
        if (Directory.Exists(tmp)) Directory.Delete(tmp, true);
        Directory.CreateDirectory(tmp);
        await using (var f = new FileStream(part, FileMode.Open, FileAccess.Read, FileShare.Read, 1 << 20))
        await using (var bz = new BZip2InputStream(f))
        await using (var tar = new TarReader(bz))
        {
            while (await tar.GetNextEntryAsync() is { } e)
            {
                var name = Files.FirstOrDefault(x => e.EntryType is TarEntryType.RegularFile or TarEntryType.V7RegularFile && Path.GetFileName(e.Name) == x);
                if (name is null || e.DataStream is null) continue;
                await using var o = new FileStream(Path.Combine(tmp, name), FileMode.Create);
                var buf = new byte[1 << 20]; long at = 0, shown = 0; int n;
                while ((n = await e.DataStream.ReadAsync(buf)) > 0)
                {
                    await o.WriteAsync(buf.AsMemory(0, n)); at += n;
                    if (at - shown > 20_000_000) { shown = at; Set("正在解压，大约一分钟…", (double)f.Position / f.Length); }
                }
            }
        }
        if (!Files.All(x => File.Exists(Path.Combine(tmp, x)))) throw new UserError("模型包里缺文件");
        if (Directory.Exists(Dir)) Directory.Delete(Dir, true);
        Directory.Move(tmp, Dir);
        File.Delete(part);
    }
}
