using TinyPinyin;

namespace NoType.Core;

/// <summary>在本机按读音挑词：只把和这句话读音相近的词交给 AI（与 Mac 版同一套规则）</summary>
public static class SoundMatch
{
    public static List<DictWord> Relevant(IEnumerable<DictWord> words, string text)
    {
        var t = Syllables(text);
        return words.Where(w => w.Note.Length > 0 || !IsHan(w.Word) || Occurs(Syllables(w.Word), t)).ToList();
    }

    /// 有读音像词典、写法却不同的地方，要交给 AI 看
    public static bool Suspicious(IEnumerable<DictWord> words, string text)
    {
        var t = Syllables(text);
        return words.Any(w => IsHan(w.Word) && !text.Contains(w.Word) && Occurs(Syllables(w.Word), t));
    }

    private static bool IsHan(string s) => s.Length > 0 && s.All(c => c is >= '一' and <= '鿿');

    public static List<string> Syllables(string s)
    {
        var r = new List<string>(); var latin = "";
        foreach (var c in s)
        {
            if (PinyinHelper.IsChinese(c)) { Flush(); r.Add(Fuzzy(PinyinHelper.GetPinyin(c).ToLowerInvariant())); }
            else if (char.IsLetter(c)) latin += char.ToLowerInvariant(c);
            else Flush();
        }
        Flush();
        return r;
        void Flush() { if (latin.Length > 0) { r.Add(latin); latin = ""; } }
    }

    private static string Fuzzy(string s)
    {
        foreach (var (a, b) in new[] { ("zh", "z"), ("ch", "c"), ("sh", "s") }) if (s.StartsWith(a)) { s = b + s[2..]; break; }
        return s.EndsWith("ng") && !s.EndsWith("ong") ? s[..^1] : s;
    }

    /// 两个音节是否容易听混：完全同音，或声母、韵母有一个相同
    public static bool Near(string a, string b)
    {
        if (a == b) return true;
        var x = Split(a); var y = Split(b);
        return x.Item2.Length > 0 && y.Item2.Length > 0 && (x.Item1 == y.Item1 || x.Item2 == y.Item2);
    }

    private static (string, string) Split(string s)
    {
        var i = s.IndexOfAny(['a', 'e', 'i', 'o', 'u', 'v']);
        return i < 0 ? (s, "") : (s[..i], s[i..]);
    }

    private static bool Occurs(List<string> w, List<string> t)
    {
        if (w.Count == 0 || t.Count < w.Count) return false;
        for (var i = 0; i <= t.Count - w.Count; i++)
        {
            var off = 0;
            for (var j = 0; j < w.Count && off <= 1; j++)
            {
                if (t[i + j] == w[j]) continue;
                var a = Split(t[i + j]); var b = Split(w[j]);
                off += w.Count > 1 && (a.Item1 == b.Item1 || a.Item2 == b.Item2) ? 1 : 9;
            }
            if (off <= 1) return true;
        }
        return false;
    }
}
