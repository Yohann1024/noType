using System.Net.Http;
using System.Net.Http.Headers;
using System.Net.Http.Json;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;

namespace NoType.Core;

public sealed class UserError(string message) : Exception(message);

public static class Ai
{
    private static readonly HttpClient Http = new(new SocketsHttpHandler { PooledConnectionIdleTimeout = TimeSpan.FromMinutes(2) }) { Timeout = Timeout.InfiniteTimeSpan };
    private static DateTime _warm = DateTime.MinValue;

    private static string Url(Settings s, string path) => s.DeepSeekBase.TrimEnd('/') + path;

    /// 说话时先把连接建好，松手后更快出字
    public static void Prewarm(Settings s)
    {
        if (s.DeepSeekKey.Length == 0 || DateTime.Now - _warm < TimeSpan.FromSeconds(20)) return;
        _warm = DateTime.Now;
        _ = Task.Run(async () =>
        {
            try
            {
                using var c = new CancellationTokenSource(5000);
                using var q = new HttpRequestMessage(HttpMethod.Get, Url(s, "/models"));
                q.Headers.Authorization = new AuthenticationHeaderValue("Bearer", s.DeepSeekKey);
                using var r = await Http.SendAsync(q, c.Token);
            }
            catch { }
        });
    }

    public static async Task<string> Chat(string system, string user, Settings s, bool json = false, bool fast = false, double? timeout = null, CancellationToken ct = default)
    {
        if (s.DeepSeekKey.Length == 0) throw new UserError("还没填 DeepSeek 的 API key");
        var body = new JsonObject
        {
            ["model"] = s.DeepSeekModel, ["temperature"] = 0.15, ["stream"] = false,
            ["messages"] = new JsonArray(new JsonObject { ["role"] = "system", ["content"] = system }, new JsonObject { ["role"] = "user", ["content"] = user }),
        };
        if (fast && s.DeepSeekModel.Contains("flash", StringComparison.OrdinalIgnoreCase)) body["thinking"] = new JsonObject { ["type"] = "disabled" };
        if (json) body["response_format"] = new JsonObject { ["type"] = "json_object" };
        using var c = CancellationTokenSource.CreateLinkedTokenSource(ct);
        c.CancelAfter(TimeSpan.FromSeconds(timeout ?? (fast ? 10 + user.Length / 30.0 : 60)));
        using var q = new HttpRequestMessage(HttpMethod.Post, Url(s, "/chat/completions")) { Content = new StringContent(body.ToJsonString(), Encoding.UTF8, "application/json") };
        q.Headers.Authorization = new AuthenticationHeaderValue("Bearer", s.DeepSeekKey);
        try
        {
            using var r = await Http.SendAsync(q, c.Token);
            var text = await r.Content.ReadAsStringAsync(c.Token);
            JsonNode? o = null;
            try { o = JsonNode.Parse(text); } catch (JsonException) { }
            if (!r.IsSuccessStatusCode) throw new UserError($"DeepSeek 请求失败（{(int)r.StatusCode}）：{o?["error"]?["message"]?.GetValue<string>() ?? text[..Math.Min(160, text.Length)]}");
            return o?["choices"]?[0]?["message"]?["content"]?.GetValue<string>().Trim() ?? throw new UserError("DeepSeek 没有返回内容");
        }
        catch (OperationCanceledException) when (!ct.IsCancellationRequested) { throw new UserError("DeepSeek 响应太慢"); }
        catch (HttpRequestException e) { throw new UserError("连不上 DeepSeek：" + e.Message); }
    }

    public static async Task<string> CohereTranscribe(byte[] wav, Settings s, CancellationToken ct)
    {
        if (s.CohereKey.Length == 0) throw new UserError("还没填 Cohere 的 API key");
        using var form = new MultipartFormDataContent { { new StringContent(s.CohereModel), "model" }, { new StringContent(s.Language), "language" } };
        var f = new ByteArrayContent(wav); f.Headers.ContentType = new MediaTypeHeaderValue("audio/wav");
        form.Add(f, "file", "audio.wav");
        using var q = new HttpRequestMessage(HttpMethod.Post, "https://api.cohere.com/v2/audio/transcriptions") { Content = form };
        q.Headers.Authorization = new AuthenticationHeaderValue("Bearer", s.CohereKey);
        using var c = CancellationTokenSource.CreateLinkedTokenSource(ct); c.CancelAfter(TimeSpan.FromSeconds(120));
        try
        {
            using var r = await Http.SendAsync(q, c.Token);
            var text = await r.Content.ReadAsStringAsync(c.Token);
            JsonNode? o = null;
            try { o = JsonNode.Parse(text); } catch (JsonException) { }
            if (!r.IsSuccessStatusCode) throw new UserError($"转写失败（{(int)r.StatusCode}）：{o?["message"]?.GetValue<string>() ?? ""}");
            return o?["text"]?.GetValue<string>().Trim() ?? "";
        }
        catch (OperationCanceledException) when (!ct.IsCancellationRequested) { throw new UserError("Cohere 响应太慢"); }
        catch (HttpRequestException e) { throw new UserError("连不上 Cohere：" + e.Message); }
    }

    public static JsonObject? Object(string reply)
    {
        int a = reply.IndexOf('{'), b = reply.LastIndexOf('}');
        if (a < 0 || b <= a) return null;
        try { return JsonNode.Parse(reply[a..(b + 1)]) as JsonObject; } catch (JsonException) { return null; }
    }

    public static string Str(JsonNode? n) => n is JsonValue v && v.TryGetValue<string>(out var s) ? s.Trim() : "";
}

public enum Kind { Insert, Answer, Search, Cancelled }
public sealed record Output(Kind Kind, string Text, string? Warning = null);

public static partial class Pipeline
{
    [GeneratedRegex(@"(^|[，。！？,.!?；;])\s*(按一?下?回车键?|回车发送|press enter)\s*[。.！!]?$", RegexOptions.IgnoreCase)]
    private static partial Regex EnterRegex();

    /// 句尾停顿后说「按回车」：返回去掉口令后的正文
    public static string? TrailingEnter(string raw)
    {
        var t = raw.Trim(); var m = EnterRegex().Match(t);
        return m.Success ? t[..m.Index] : null;
    }

    private static readonly string[] NeedsAi = ["嗯", "啊", "呃", "哎", "额", "那个", "就是", "然后", "不对", "不是", "算了", "改成", "不要", "换行", "另起", "号", "分段"];

    /// 「好的」这种短句没什么可整理的，直接出字
    public static string? Quick(string raw, IReadOnlyList<DictWord> words)
    {
        var t = raw.Trim().Trim('。', '.', '，', ',').Trim();
        if (t.Length is 0 or > 6 || !t.All(c => c is >= '一' and <= '鿿') || NeedsAi.Any(t.Contains)) return null;
        if (SoundMatch.Suspicious(words, t)) return null;
        return words.Any(w => w.Note.Split('/', '、', ',').Any(n => n.Trim().Length > 0 && t.Contains(n.Trim()))) ? null : t;
    }

    private static string Norm(string s)
    {
        var t = new string(s.ToLowerInvariant().Where(char.IsLetterOrDigit).ToArray());
        foreach (var p in new[] { "嗯", "呃", "啊", "那个", "帮我输入", "帮我发一下", "帮我发", "发一下", "输入" })
            if (t.StartsWith(p) && t.Length > p.Length + 1) return t[p.Length..];
        return t;
    }

    private static string Expand(string t, IReadOnlyList<Snippet> l)
    {
        foreach (var s in l.Where(s => s.Trigger.Length >= 2 && s.Expansion.Length > 0))
            if (t.Contains(s.Trigger, StringComparison.OrdinalIgnoreCase) && !t.Contains(s.Expansion)) t = t.Replace(s.Trigger, s.Expansion, StringComparison.OrdinalIgnoreCase);
        return t;
    }

    /// 回答里带了没转义的引号，JSON 就解析不了：直接把正文取出来，别把代码显示给用户
    internal static Output Salvage(string reply)
    {
        var a = Regex.Match(reply, "\"content\"\\s*:\\s*\""); var b = Regex.Match(reply, "\"\\s*\\}\\s*$");
        if (!a.Success || !b.Success || b.Index < a.Index + a.Length) return new(Kind.Answer, reply);
        var text = reply[(a.Index + a.Length)..b.Index].Replace("\\n", "\n").Replace("\\\"", "\"");
        return new(Regex.IsMatch(reply[..a.Index], "\"type\"\\s*:\\s*\"(write|edit)\"") ? Kind.Insert : Kind.Answer, text);
    }

    public static async Task<Output> Produce(string raw, Mode mode, string app, string title, string selection, string clip, Settings s,
        IReadOnlyList<DictWord> words, IReadOnlyList<Snippet> snippets, CancellationToken ct = default, IReadOnlyList<Hint>? unsure = null, string screen = "")
    {
        var near = SoundMatch.Relevant(words, raw);
        var user = $"<transcript>\n{raw}\n</transcript>";
        switch (mode)
        {
            case Mode.Dictate:
                var n = Norm(raw);
                if (snippets.FirstOrDefault(x => Norm(x.Trigger) is { Length: > 0 } t && t == n) is { } hit) return new(Kind.Insert, hit.Expansion);
                unsure ??= [];
                if (s.Polish && unsure.Count == 0 && Quick(raw, words) is { } q) return new(Kind.Insert, q);
                if (!s.Polish) return new(Kind.Insert, Expand(raw, snippets));
                if (s.DeepSeekKey.Length == 0) return new(Kind.Insert, Expand(raw, snippets), "没填 DeepSeek key，输出的是原话");
                try
                {
                    var latin = HabitWords.Terms(Habits.Counts);
                    var t = await Ai.Chat(Prompts.Dictate(app, s.UseContext ? title : "", near, snippets, s, unsure, latin), user, s, fast: true, ct: ct);
                    if (t.Length == 0 || t == Prompts.Cancel) return new(Kind.Cancelled, "");
                    // 快捷短语展开后的内容不参与比对，否则会被当成 AI 自己加的
                    if (!snippets.Any(x => x.Expansion.Length > 0 && t.Contains(x.Expansion)))
                        t = EditGuard.Check(raw, t, near.Select(w => w.Word).Concat(s.OccupationTerms).Concat(latin).Concat(unsure.Select(h => h.Word)), title + " " + screen);
                    t = Expand(t, snippets);
                    var extra = snippets.Where(x => x.Expansion.Length > 0).Sum(x => (t.Split(x.Expansion).Length - 1) * x.Expansion.Length);
                    // 比原话长出一大截，多半是在答题而不是整理
                    return new(Kind.Insert, t.Length > raw.Length * 3 + 60 + extra ? raw : t);
                }
                catch (UserError e) { return new(Kind.Insert, Expand(raw, snippets), e.Message + "，输出的是原话"); }

            case Mode.Translate:
                return new(Kind.Insert, await Ai.Chat(Prompts.Translate(near, s), user, s, fast: true, ct: ct));

            default:
                var sel = selection.Trim().Length > 0;
                var reply = await Ai.Chat(sel ? Prompts.AskSelection(app) : Prompts.Ask(app, s.UseContext ? title : "", clip, s),
                    sel ? $"<selection>\n{selection}\n</selection>\n<voice>\n{raw}\n</voice>" : $"<voice>\n{raw}\n</voice>", s, json: true, ct: ct);
                var o = Ai.Object(reply); var content = Ai.Str(o?["content"]);
                if (content.Length == 0) return Salvage(reply);
                return Ai.Str(o?["type"]) switch { "edit" or "write" => new(Kind.Insert, content), "search" => new(Kind.Search, content), _ => new(Kind.Answer, content) };
        }
    }
}

public static class Learning
{
    public static event Action<LearnedNotice>? Learned;

    public static async Task Correct(HistoryItem? item, string before, string after)
    {
        before = before.Trim(); after = after.Trim();
        var s = Store.Settings;
        if (after.Length == 0 || before == after) return;
        if (item is not null) { item.Corrected = after; Store.SaveHistory(); }
        if (s.DeepSeekKey.Length == 0) return;
        JsonObject? o;
        try { o = Ai.Object(await Ai.Chat(Prompts.ExtractCorrection, $"应用：{item?.App}\n语音转写原话：{item?.Raw ?? before}\n说写输出：{before}\n用户修改后：{after}", s, json: true, fast: true)); }
        catch (UserError) { return; }
        var added = new List<(string Word, string Note)>();
        foreach (var e in o?["dictionary"] as JsonArray ?? [])
            if (e is JsonObject d && Ai.Str(d["word"]) is { Length: > 0 } w && Store.Upsert(w, Ai.Str(d["note"]), true)) added.Add((w, Ai.Str(d["note"])));
        if (added.Count == 0) return;
        if (item is not null) { item.Learned = added.Select(x => x.Word).ToList(); Store.SaveHistory(); }
        Learned?.Invoke(new LearnedNotice { Word = added[0].Word, Wrong = added[0].Note, More = added.Count - 1, Total = Store.Dictionary.Count });
    }

    private static bool _busy;
    public static bool Busy => _busy;
    public static bool NeedsTerms => Store.Settings.Occupation.Trim() is { Length: > 0 } j && j != Store.Settings.OccupationTermsFor;

    /// 按职业准备专业词。没填 key 时不做，填好后再调一次就会补上
    public static async Task RefreshTerms()
    {
        var s = Store.Settings; var job = s.Occupation.Trim();
        if (job.Length == 0)
        {
            if (s.OccupationTerms.Count > 0) { s.OccupationTerms = []; s.OccupationTermsFor = ""; Store.SaveSettings(); }
            return;
        }
        if (!NeedsTerms || _busy || s.DeepSeekKey.Length == 0) return;
        _busy = true; Store.SaveSettings();
        try
        {
            var o = Ai.Object(await Ai.Chat(Prompts.OccupationTerms, "职业：" + job, s, json: true, fast: true, timeout: 90));
            if (o?["terms"] is JsonArray a && s.Occupation.Trim() == job)
            {
                s.OccupationTerms = a.Select(Ai.Str).Where(x => x.Length is > 0 and <= 24).Distinct(StringComparer.OrdinalIgnoreCase).Take(80).ToList();
                s.OccupationTermsFor = job;
            }
        }
        catch (UserError) { }
        finally { _busy = false; Store.SaveSettings(); }
        if (s.Occupation.Trim() != job) await RefreshTerms();
    }

    public static readonly string[] Jobs = ["产品经理", "程序员", "设计师", "运营", "销售", "老师", "学生", "医生", "律师", "会计", "自媒体", "电商"];
}
