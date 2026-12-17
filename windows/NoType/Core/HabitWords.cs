using System.Runtime.InteropServices;
using System.Text.RegularExpressions;

namespace NoType.Core;

public sealed record Hint(string Heard, string Word);

/// <summary>
/// 从用户说过的话和当前窗口里找线索：哪些地方可能听错了、正确的词可能是什么（与 Mac 版同一套规则）。
/// 全部在本机按读音比对，只把挑出来的几个词交给 AI，不会把整屏文字发出去。
/// </summary>
public static partial class HabitWords
{
    private const string Edges = "的了是在和就也都还把被给我你他她它这那个有不没要会能去来吗呢吧啊呀一很太又再跟对让从到";
    private static bool Edge(char c) => Edges.Contains(c);
    public static bool IsHan(string s) => s.Length > 0 && s.All(c => c is >= '一' and <= '鿿');

    /// 词 → 在多少段话里出现过。相邻的短词也拼起来算，「已付定金」「查看详情」这种说法才认得出
    public static Dictionary<string, int> Count(IEnumerable<string> texts)
    {
        var o = new Dictionary<string, int>();
        foreach (var text in texts)
        {
            var seen = new HashSet<string>(); var prev = "";
            foreach (var (st, len) in WordBreak.Split(text))
            {
                var w = text.Substring(st, len);
                if (IsHan(w))
                {
                    if (w.Length is >= 2 and <= 6) seen.Add(w);
                    if (prev.Length > 0 && prev.Length + w.Length is >= 2 and <= 5 && !Edge(prev[0]) && !Edge(w[^1])) seen.Add(prev + w);
                    prev = w;
                }
                else
                {
                    if (w.Length is >= 2 and <= 20 && w.All(char.IsAsciiLetterOrDigit) && w.Any(char.IsAsciiLetterUpper)) seen.Add(w);
                    prev = "";
                }
            }
            foreach (var w in seen) o[w] = o.GetValueOrDefault(w) + 1;
        }
        return o;
    }

    [GeneratedRegex("[A-Za-z][A-Za-z0-9]+")] private static partial Regex Latin();

    /// 原文里读音像常用词、写法却不同的地方
    public static List<Hint> Hints(string raw, IReadOnlyDictionary<string, int> habits, IReadOnlyList<DictWord> words, string screen = "", int limit = 40)
    {
        var freq = habits.Where(x => x.Value >= 3).ToDictionary(x => x.Key, x => x.Value);
        foreach (var w in words) freq[w.Word] = freq.GetValueOrDefault(w.Word) + 12;
        // 屏幕上正显示着的词最可信，出现一次就算数
        if (screen.Length > 0) foreach (var (w, n) in Count(screen.Split('\n'))) freq[w] = freq.GetValueOrDefault(w) + 4 + n;

        var index = new Dictionary<string, List<string>>();
        void Put(string k, string w) { if (!index.TryGetValue(k, out var l)) index[k] = l = []; l.Add(w); }
        foreach (var w in freq.Keys.Where(IsHan))
        {
            var y = SoundMatch.Syllables(w);
            if (y.Count != w.Length) continue;
            Put(string.Join(' ', y), w);
            for (var i = 0; i < y.Count; i++) { var k = y.ToArray(); k[i] = "*"; Put(string.Join(' ', k), w); }
        }

        var found = new List<(Hint h, double score)>();
        for (var at = 0; at < raw.Length;)
        {
            if (raw[at] is < '一' or > '鿿') { at++; continue; }
            var end = at; while (end < raw.Length && raw[end] is >= '一' and <= '鿿') end++;
            var run = raw[at..end]; at = end;
            var ys = SoundMatch.Syllables(run);
            if (ys.Count != run.Length) continue;
            // 词的边界：「是由」「的时」这种跨着两个词的片段不算
            var cut = new HashSet<int> { 0, run.Length };
            foreach (var (s, l) in WordBreak.Split(run)) { cut.Add(s); cut.Add(s + l); }
            for (var n = 2; n <= Math.Min(6, run.Length); n++)
                for (var i = 0; i + n <= run.Length; i++)
                {
                    var whole = cut.Contains(i) && cut.Contains(i + n);
                    var solid = !Edge(run[i]) && !Edge(run[i + n - 1]);
                    var heard = run.Substring(i, n); var y = ys.GetRange(i, n); var own = freq.GetValueOrDefault(heard);
                    void Add(string w, bool exact)
                    {
                        if (w == heard || raw.Contains(w)) return;
                        var f = freq[w];
                        // 原来的说法本身也常用，就别怀疑它
                        if (f < own * (exact ? 1.5 : 5) || (!exact && own > 2)) return;
                        found.Add((new(heard, w), (double)f * (exact ? 4 : 1) * n));
                    }
                    if ((solid || n >= 3) && index.TryGetValue(string.Join(' ', y), out var same)) foreach (var w in same) Add(w, true);
                    if (!whole || !solid) continue;
                    for (var j = 0; j < n; j++)
                    {
                        var k = y.ToArray(); k[j] = "*";
                        if (!index.TryGetValue(string.Join(' ', k), out var close)) continue;
                        foreach (var w in close) { var z = SoundMatch.Syllables(w); if (z[j] != y[j] && SoundMatch.Near(z[j], y[j])) Add(w, false); }
                    }
                }
        }
        // 英文缩写少听一个字母：CM → CRM
        var terms = freq.Where(x => !IsHan(x.Key)).ToList();
        foreach (Match m in Latin().Matches(raw))
        {
            var h = m.Value.ToLowerInvariant(); var own = terms.Where(t => t.Key.ToLowerInvariant() == h).Sum(t => t.Value);
            foreach (var (w, f) in terms)
                if (w.ToLowerInvariant() != h && f >= own * 4 && Math.Abs(w.Length - h.Length) <= 2 && EditGuard.Distance(h, w.ToLowerInvariant()) <= Math.Max(1, w.Length / 3)) found.Add((new(m.Value, w), f * 8.0));
        }
        // 用户纠正过的说法
        foreach (var w in words)
            foreach (var a in w.Note.Split('/', '、', ',', '，').Select(x => x.Trim()))
                if (a.Length >= 2 && raw.Contains(a) && !raw.Contains(w.Word)) found.Add((new(a, w.Word), 1e6));

        var o = new List<Hint>();
        foreach (var (h, _) in found.OrderByDescending(x => x.score))
        {
            if (o.Contains(h) || o.Count(x => x.Heard == h.Heard) >= 4) continue;
            o.Add(h);
            if (o.Count == limit) break;
        }
        return o;
    }

    /// 对着录音打过分之后：读音完全一样、也和原来一样像的直接换上；差一点的留给 AI 看整句话定；其余的丢掉
    public const double Sure = -2.6, Maybe = -6.5;

    public static (string text, List<Hint> unsure) Settle(string raw, IReadOnlyList<Hint> hints, IReadOnlyList<double> scores, IReadOnlyDictionary<string, int> habits, IReadOnlyList<DictWord> words)
    {
        var text = raw; var taken = new List<string>(); var unsure = new List<Hint>();
        var mine = words.Select(w => w.Word).ToHashSet();
        var ranked = hints.Zip(scores).Select(x => (h: x.First, s: x.Second, same: Sounds(x.First))).OrderByDescending(x => x.s + (x.same ? 3 : 0)).ToList();
        foreach (var (h, s, same) in ranked)
        {
            if (!text.Contains(h.Heard) || taken.Any(t => t.Intersect(h.Heard).Any())) continue;
            // 几个候选咬得很紧，说明录音本身分不出来
            var rival = ranked.Any(x => x.h.Heard == h.Heard && x.h.Word != h.Word && Math.Abs(x.s - s) < 1 && x.same == same);
            if (same && s >= Sure && !rival) { text = text.Replace(h.Heard, h.Word); taken.Add(h.Heard); }
            else if (s >= Maybe && (same || (s >= Sure && (mine.Contains(h.Word) || habits.GetValueOrDefault(h.Word) >= 5)))) unsure.Add(h);
        }
        // 读音也像词典里的词（多半是人名）：以词典为准，不拿普通词去干扰
        unsure.RemoveAll(h => !mine.Contains(h.Word) && mine.Any(w => Alike(w, h.Heard)));
        return (text, unsure);
    }

    private static bool Sounds(Hint h) => !IsHan(h.Word) || SoundMatch.Syllables(h.Heard).SequenceEqual(SoundMatch.Syllables(h.Word));

    private static bool Alike(string a, string b)
    {
        if (a.Length != b.Length || !IsHan(a) || !IsHan(b)) return false;
        var z = SoundMatch.Syllables(a).Zip(SoundMatch.Syllables(b)).ToList();
        return z.All(x => SoundMatch.Near(x.First, x.Second)) && z.Any(x => x.First == x.Second);
    }

    /// 用户常说的英文词和缩写，识别模型最容易听错
    public static List<string> Terms(IReadOnlyDictionary<string, int> habits, int limit = 40) =>
        habits.Where(x => x.Value >= 3 && !IsHan(x.Key)).OrderByDescending(x => x.Value).Take(limit).Select(x => x.Key).ToList();
}

/// <summary>分词：用系统自带的 ICU，和 Mac 版是同一套中文词典，不用另外带词库</summary>
public static class WordBreak
{
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)] private delegate nint OpenFn(int type, [MarshalAs(UnmanagedType.LPStr)] string locale, nint text, int len, out int status);
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)] private delegate int NextFn(nint it);
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)] private delegate void CloseFn(nint it);
    private static readonly OpenFn? Open; private static readonly NextFn? Next; private static readonly CloseFn? Close;
    public static bool Ready => Open is not null;

    static WordBreak()
    {
        foreach (var lib in new[] { "icu.dll", "icuuc.dll", "/usr/lib/libicucore.dylib" })
        {
            if (!NativeLibrary.TryLoad(lib, out var h)) continue;
            if (!NativeLibrary.TryGetExport(h, "ubrk_open", out var a) || !NativeLibrary.TryGetExport(h, "ubrk_next", out var b) || !NativeLibrary.TryGetExport(h, "ubrk_close", out var c)) continue;
            Open = Marshal.GetDelegateForFunctionPointer<OpenFn>(a); Next = Marshal.GetDelegateForFunctionPointer<NextFn>(b); Close = Marshal.GetDelegateForFunctionPointer<CloseFn>(c);
            return;
        }
    }

    public static List<(int start, int len)> Split(string s)
    {
        var o = new List<(int, int)>();
        if (s.Length == 0) return o;
        if (Open is null) { for (var i = 0; i < s.Length; i++) o.Add((i, 1)); return o; }   // 太老的系统没有 ICU：退回一个字一个字
        var p = Marshal.StringToHGlobalUni(s);
        try
        {
            var it = Open(1, "zh", p, s.Length, out var st);
            if (st > 0 || it == 0) { for (var i = 0; i < s.Length; i++) o.Add((i, 1)); return o; }
            for (int a = 0, b; (b = Next!(it)) >= 0; a = b) o.Add((a, b - a));
            Close!(it);
        }
        finally { Marshal.FreeHGlobal(p); }
        return o;
    }
}
