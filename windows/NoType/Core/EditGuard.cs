using System.Text.RegularExpressions;

namespace NoType.Core;

/// <summary>
/// 检查 AI 整理稿的改动：读音对不上的硬换词、凭空消失的整句，退回用户原话（与 Mac 版同一套规则）。
/// 宁可留下看得出来的错字，也不要一句通顺的假话。
/// </summary>
public static partial class EditGuard
{
    private sealed record Tok(string Key, string Syl, int Start, int End, bool Han) { public bool Num => Key[0] == '#'; }

    private const string Digits = "零一二三四五六七八九", Stops = ",，。.!！?？;；", Negative = "不没别未无非";
    private static readonly HashSet<char> Light = new("的地得了着过是就也都还又呢吗吧啊呀哦嗯呃额哎唉诶嘛啦么个这那它他她们把给去来要会能可以在有和跟与及并且而但所以因为如果话说样子里面上下中当时候然后后其实什一些自己进行对于为到从被让已经很非常比较再才只直接我你您呵点种此则即等之");
    private static readonly string[] Fillers = ["就是说", "怎么说呢", "的话", "然后", "那个", "这个", "就是", "还有", "其实", "比如说", "对吧", "是吧", "什么的", "这样子", "这样的话", "你知道", "相当于", "第一", "第二", "第三", "第四", "第五", "首先", "其次", "最后", "另外"];
    private static readonly string[] Corrections = ["不对", "不是", "说错", "算了", "改成", "换成", "应该是", "我是说", "当我没说", "不要了", "哦不", "取消", "wait", "actually", "sorry"];
    private static readonly string[] Meta = ["第一", "第二", "第三", "第四", "问题", "需求", "你觉得", "好吧", "怎么说"];

    public static string Check(string raw, string o, IEnumerable<string> licensed, string seen = "")
    {
        List<Tok> a = Tokens(raw), b = Tokens(o);
        if (a.Count == 0 || b.Count == 0 || (long)a.Count * b.Count > 4_000_000) return o;
        var lic = licensed.Select(x => x.ToLowerInvariant()).Where(x => x.Length >= 2).ToHashSet();
        // 窗口里正显示着的英文名，AI 照着改的可以信
        var shown = Word().Matches(seen.ToLowerInvariant()).Select(m => m.Value).ToHashSet();
        var text = o;
        foreach (var h in Hunks(a, b).AsEnumerable().Reverse())
        {
            List<Tok> ra = a[h.a0..h.a1], rb = b[h.b0..h.b1];
            if (Allowed(ra, rb, h, a, b, raw, lic)) continue;
            if (Content(ra).Any(t => !t.Han) && Content(rb).FirstOrDefault(t => !t.Han) is { } name && shown.Contains(name.Key)) continue;
            var from = ra.Count == 0 ? "" : raw[ra[0].Start..ra[^1].End];
            if (rb.Count > 0)
            {
                // 「版本的 noType」退回成中文时，前面为英文留的空格也去掉
                var st = rb[0].Start; if (st > 0 && !rb[0].Han && from.Length > 0 && from[0] >= '一' && text[st - 1] == ' ') st--;
                text = text[..st] + from + text[rb[^1].End..]; continue;
            }
            // 被删掉的整句补回原来的位置，连同它前后的停顿
            var at = h.b0 > 0 ? b[h.b0 - 1].End : 0;
            var lead = ra[0].Start > 0 && Stops.Contains(raw[ra[0].Start - 1]) && at > 0 ? "，" : "";
            var end = ra[^1].End;
            var tail = lead.Length == 0 && end < raw.Length && Stops.Contains(raw[end]) && (at == o.Length || !Stops.Contains(o[at])) ? "，" : "";
            text = text[..at] + lead + from + tail + text[at..];
        }
        return text;
    }

    private static bool Allowed(List<Tok> ra, List<Tok> rb, (int a0, int a1, int b0, int b1) h, List<Tok> a, List<Tok> b, string raw, HashSet<string> lic)
    {
        string from = Join(ra), to = Join(rb);
        // 改口：附近有「不对」「算了」这类话，删和换都听 AI 的
        var near = Join(a[Math.Max(0, h.a0 - 4)..Math.Min(a.Count, h.a1 + 4)]);
        if (Corrections.Any(near.Contains)) return true;
        List<Tok> ca = Content(ra), cb = Content(rb);
        if (ra.Count > 0 && rb.Count > 0)
        {
            var wide = Join(b[Math.Max(0, h.b0 - 3)..Math.Min(b.Count, h.b1 + 3)]);
            var known = lic.Any(x => x.Contains(to) ? wide.Contains(x) : to.Contains(x));
            if (lic.Contains(to) && !ra[0].Han && ra[0].Syl[0] == rb[0].Syl[0]) return true;
            if (Similar(ra, rb, known) || (ca.Count > 0 && cb.Count > 0 && Similar(ca, cb, known))) return true;
        }
        // 数字必须和说的一致
        if (ra.Count <= 3 && rb.Count <= 3 && ca.Any(t => t.Num) && cb.Any(t => t.Num) && !cb.Where(t => t.Num).All(t => a.Any(x => x.Key == t.Key))) return false;

        var bw = b[Math.Max(0, h.b0 - 25)..Math.Min(b.Count, h.b1 + 25)].Select(t => t.Key).ToHashSet();
        var aw = a[Math.Max(0, h.a0 - 25)..Math.Min(a.Count, h.a1 + 25)].Select(t => t.Key).ToHashSet();
        var lost = ca.Where(t => !bw.Contains(t.Key)).ToList(); var added = cb.Where(t => !aw.Contains(t.Key)).ToList();
        // 同一个位置硬换成读音不搭的词：退回。长段重新组织语句的不管，硬拼回去反而读不通
        if (lost.Count > 0 && added.Count > 0)
            return !(raw[ra[0].Start..ra[^1].End].All(c => char.IsLetterOrDigit(c) || c == ' ') && ra.Count <= 6 && rb.Count <= 6);
        // 整个分句凭空消失：补回来
        if (rb.Count == 0 && WholeClause(ra, raw))
            return lost.Count == 0 || (lost.Count < 2 && !lost.Any(t => Negative.Contains(t.Key[0]))) || Meta.Any(from.Contains);
        return true;
    }

    private static string Join(List<Tok> t) => string.Concat(t.Select(x => x.Key));

    private static bool WholeClause(List<Tok> t, string raw) => t.Count >= 3
        && (t[0].Start == 0 || Stops.Contains(raw[t[0].Start - 1])) && (t[^1].End == raw.Length || Stops.Contains(raw[t[^1].End]));

    /// 去掉口头语和虚字后剩下的实在内容
    private static List<Tok> Content(List<Tok> t)
    {
        var keep = Enumerable.Repeat(true, t.Count).ToArray();
        foreach (var f in Fillers)
            for (var i = 0; i + f.Length <= t.Count; i++)
                if (Enumerable.Range(0, f.Length).All(j => t[i + j].Key.Length == 1 && t[i + j].Key[0] == f[j])) for (var j = 0; j < f.Length; j++) keep[i + j] = false;
        return t.Where((x, i) => keep[i] && x.Key != "#1" && !(x.Key.Length == 1 && Light.Contains(x.Key[0]))).ToList();
    }

    private static bool Similar(List<Tok> a, List<Tok> b, bool loose)
    {
        if (a.Count == b.Count && a.All(t => t.Han) && b.All(t => t.Han))
        {
            var off = a.Zip(b).Where(z => z.First.Syl != z.Second.Syl).Sum(z => SoundMatch.Near(z.First.Syl, z.Second.Syl) ? 1 : 3);
            // 一两个字的词差一个音就可能是另一个词，只有认识的词才放行
            if (off == 0 || (loose && off <= Math.Max(1, a.Count / 2)) || (a.Count >= 3 && off <= 1)) return true;
        }
        string x = string.Concat(a.Select(t => t.Syl)), y = string.Concat(b.Select(t => t.Syl));
        if (x.Length == 0 || y.Length == 0 || x[0] == '#' || y[0] == '#') return false;
        // 英文拼错一两个字母很常见：scale → skill
        var latin = a.All(t => !t.Han) && b.All(t => !t.Han) && x[0] == y[0];
        return 1 - (double)Distance(x, y) / Math.Max(x.Length, y.Length) >= (loose || latin ? 0.4 : 0.7);
    }

    public static int Distance(string a, string b)
    {
        var d = Enumerable.Range(0, b.Length + 1).ToArray();
        for (var i = 1; i <= a.Length; i++)
        {
            var prev = d[0]; d[0] = i;
            for (var j = 1; j <= b.Length; j++) { var t = d[j]; d[j] = Math.Min(Math.Min(d[j] + 1, d[j - 1] + 1), prev + (a[i - 1] == b[j - 1] ? 0 : 1)); prev = t; }
        }
        return d[b.Length];
    }

    private static List<(int a0, int a1, int b0, int b1)> Hunks(List<Tok> a, List<Tok> b)
    {
        int n = a.Count, m = b.Count; var d = new float[n + 1, m + 1];
        for (var i = 0; i <= n; i++) d[i, 0] = i;
        for (var j = 0; j <= m; j++) d[0, j] = j;
        static float Sub(Tok x, Tok y) => x.Key == y.Key ? 0 : x.Han && y.Han ? x.Syl == y.Syl ? 0.4f : SoundMatch.Near(x.Syl, y.Syl) ? 1.2f : 1.7f : 1.5f;
        for (var i = 1; i <= n; i++) for (var j = 1; j <= m; j++) d[i, j] = Math.Min(Math.Min(d[i - 1, j] + 1, d[i, j - 1] + 1), d[i - 1, j - 1] + Sub(a[i - 1], b[j - 1]));
        var o = new List<(int, int, int, int)>(); int p = n, q = m, ea = n, eb = m; var open = false;
        while (p > 0 || q > 0)
        {
            if (p > 0 && q > 0 && a[p - 1].Key == b[q - 1].Key && Math.Abs(d[p, q] - d[p - 1, q - 1]) < 0.001)
            {
                if (open) { o.Add((p, ea, q, eb)); open = false; }
                p--; q--; continue;
            }
            if (!open) { open = true; ea = p; eb = q; }
            if (p > 0 && q > 0 && Math.Abs(d[p, q] - d[p - 1, q - 1] - Sub(a[p - 1], b[q - 1])) < 0.001) { p--; q--; }
            else if (p > 0 && Math.Abs(d[p, q] - d[p - 1, q] - 1) < 0.001) p--; else q--;
        }
        if (open) o.Add((0, ea, 0, eb));
        o.Reverse();
        return o;
    }

    [GeneratedRegex(@"\G\d{1,2}[.、．)]\s*")] private static partial Regex Bullet();

    [GeneratedRegex("[a-z0-9]{3,}")] private static partial Regex Word();

    private static List<Tok> Tokens(string s)
    {
        var o = new List<Tok>(); var line = true;
        for (var i = 0; i < s.Length;)
        {
            var c = s[i];
            if (c == '\n') { line = true; i++; continue; }
            // 列表序号是排版，不算内容
            if (line && char.IsAsciiDigit(c) && Bullet().Match(s, i) is { Success: true } m && !(i + m.Length < s.Length && s[i + m.Length - 1] == '.' && char.IsAsciiDigit(s[i + m.Length]))) { i += m.Length; line = false; continue; }
            if (!char.IsWhiteSpace(c)) line = false;
            if (Number(s, i) is { } num) { o.Add(new("#" + num.v, "#" + num.v, i, num.end, false)); i = num.end; continue; }
            if (char.IsAsciiLetter(c))
            {
                var e = i; while (e < s.Length && char.IsAsciiLetterOrDigit(s[e])) e++;
                var w = s[i..e].ToLowerInvariant(); o.Add(new(w, w, i, e, false)); i = e; continue;
            }
            if (c is >= '一' and <= '鿿') o.Add(new(c.ToString(), SoundMatch.Syllables(c.ToString()).FirstOrDefault() ?? c.ToString(), i, i + 1, true));
            i++;
        }
        return o;
    }

    private static int Digit(char c) => char.IsAsciiDigit(c) ? c - '0' : c == '〇' ? 0 : c == '两' ? 2 : Digits.IndexOf(c);
    private static double Unit(char c) => c switch { '十' => 10, '百' => 100, '千' => 1000, '万' => 1e4, '亿' => 1e8, _ => 0 };

    /// 「十二月」和「12 月」、「零点零五」和「0.05」算同一个数
    private static (string v, int end)? Number(string s, int start)
    {
        var i = start; var percent = false;
        if (string.CompareOrdinal(s, i, "百分之", 0, 3) == 0) { percent = true; i += 3; if (i >= s.Length) return null; }
        if (Digit(s[i]) < 0 && s[i] != '十') return null;
        double total = 0, part = 0, cur = 0, frac = 0, scale = 0; var run = 0;
        for (; i < s.Length; i++)
        {
            var c = s[i]; var v = Digit(c); var u = Unit(c);
            if (v >= 0) { if (scale > 0) { frac += v * scale; scale /= 10; } else { cur = run > 0 ? cur * 10 + v : v; run++; } }
            else if (u > 0) { if (u >= 1e4) { total = (total + part + cur + frac) * u; part = 0; frac = 0; scale = 0; } else part += (cur == 0 ? 1 : cur) * u; cur = 0; run = 0; }
            else if (c is '点' or '.' && scale == 0 && i + 1 < s.Length && Digit(s[i + 1]) >= 0) scale = 0.1;
            else if (c == ',' && run > 0 && char.IsAsciiDigit(s[i - 1]) && i + 3 < s.Length && s.AsSpan(i + 1, 3).IndexOfAnyExceptInRange('0', '9') < 0) { }
            else break;
        }
        if (i < s.Length && s[i] == '%') { percent = true; i++; }
        return ((total + part + cur + frac).ToString("G6", System.Globalization.CultureInfo.InvariantCulture) + (percent ? "%" : ""), i);
    }
}
