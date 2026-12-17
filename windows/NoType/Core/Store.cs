using System.IO;
using System.Security.Cryptography;
using System.Text;
using System.Text.Encodings.Web;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace NoType.Core;

public enum Mode { Dictate, Ask, Translate }
public enum Engine { Local, Cloud }

public sealed class Settings
{
    public Engine Engine { get; set; } = Engine.Local;
    public bool Clean { get; set; } = true;
    public string ModelMirror { get; set; } = "";          // 下载加速前缀，例如 https://xxx/
    [JsonIgnore] public string CohereKey { get; set; } = "";
    [JsonIgnore] public string DeepSeekKey { get; set; } = "";
    // key 用 Windows 账户加密后再落盘
    public string CohereKeyEnc { get => Secret.Protect(CohereKey); set => CohereKey = Secret.Unprotect(value); }
    public string DeepSeekKeyEnc { get => Secret.Protect(DeepSeekKey); set => DeepSeekKey = Secret.Unprotect(value); }
    public string CohereModel { get; set; } = "cohere-transcribe-2.0";
    public string DeepSeekBase { get; set; } = "https://api.deepseek.com";
    public string DeepSeekModel { get; set; } = "deepseek-flash";
    public string TalkKey { get; set; } = "RAlt";          // RAlt / RCtrl / F8 / F9
    public string Language { get; set; } = "zh";
    public string TranslateTarget { get; set; } = "英语";
    public int Microphone { get; set; } = -1;              // -1 跟随系统
    public bool Sounds { get; set; } = true;
    public bool MuteBackground { get; set; } = true;
    public bool Polish { get; set; } = true;
    public bool AutoFormat { get; set; } = true;
    public bool UseContext { get; set; } = true;
    public bool AutoLearn { get; set; } = true;
    public string StyleRule { get; set; } = "";
    public string Occupation { get; set; } = "";
    public List<string> OccupationTerms { get; set; } = [];
    public string OccupationTermsFor { get; set; } = "";
    public int HistoryDays { get; set; } = -1;             // -1 永久，0 不保存
    public bool OnboardingDone { get; set; }
    public int OnboardingStep { get; set; }

    [JsonIgnore] public string TalkKeyName => TalkKey switch { "RCtrl" => "右 Ctrl", "F8" => "F8", "F9" => "F9", _ => "右 Alt" };
}

public sealed class DictWord
{
    public string Word { get; set; } = "";
    public string Note { get; set; } = "";                 // 常被听成什么
    public bool Auto { get; set; }
    public DateTime Created { get; set; } = DateTime.Now;
}

public sealed class Snippet { public string Trigger { get; set; } = ""; public string Expansion { get; set; } = ""; }

public sealed class HistoryItem
{
    public Guid Id { get; set; } = Guid.NewGuid();
    public DateTime Date { get; set; } = DateTime.Now;
    public Mode Mode { get; set; }
    public string Raw { get; set; } = "";
    public string Text { get; set; } = "";
    public string? Corrected { get; set; }
    public List<string>? Learned { get; set; }
    public string App { get; set; } = "";
    public double Seconds { get; set; }
    public string? Audio { get; set; }
    [JsonIgnore] public string Shown => Corrected ?? Text;
}

public sealed class LearnedNotice
{
    public string Word = "", Wrong = "", Habit = "";
    public int More, Total;
}

internal static class Secret
{
    public static string Protect(string s)
    {
        if (string.IsNullOrEmpty(s)) return "";
        return Convert.ToBase64String(ProtectedData.Protect(Encoding.UTF8.GetBytes(s), null, DataProtectionScope.CurrentUser));
    }
    public static string Unprotect(string s)
    {
        if (string.IsNullOrEmpty(s)) return "";
        try { return Encoding.UTF8.GetString(ProtectedData.Unprotect(Convert.FromBase64String(s), null, DataProtectionScope.CurrentUser)); }
        catch { return ""; }                               // 换了电脑或账户就解不开，重新填
    }
}

public static class Store
{
    public static readonly string Dir = Environment.GetEnvironmentVariable("NOTYPE_DATA") is { Length: > 0 } d
        ? d : Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "noType");
    public static string Recordings => Path.Combine(Dir, "Recordings");
    /// 模型大，放在不随账户漫游的目录
    public static string Models => Environment.GetEnvironmentVariable("NOTYPE_DATA") is { Length: > 0 } ? Path.Combine(Dir, "models")
        : Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "noType", "models");

    private static readonly JsonSerializerOptions Json = new() { WriteIndented = true, Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping };
    private static readonly object Gate = new();

    public static Settings Settings { get; private set; } = new();
    public static List<HistoryItem> History { get; private set; } = [];
    public static List<DictWord> Dictionary { get; private set; } = [];
    public static List<Snippet> Snippets { get; private set; } = [];
    public static string LastText = "";
    public static event Action? Changed;

    public static void Load()
    {
        System.IO.Directory.CreateDirectory(Recordings);
        Settings = Read<Settings>("settings.json") ?? new();
        History = Read<List<HistoryItem>>("history.json") ?? [];
        Dictionary = Read<List<DictWord>>("dictionary.json") ?? [];
        Snippets = Read<List<Snippet>>("snippets.json") ?? [];
        Prune();
        Habits.Load(Path.Combine(Dir, "habit_words.json"), History.Where(h => h.Mode == Mode.Dictate).Select(h => h.Shown).ToList());
    }

    private static T? Read<T>(string name) where T : class
    {
        var p = Path.Combine(Dir, name);
        if (!File.Exists(p)) return null;
        try { return JsonSerializer.Deserialize<T>(File.ReadAllText(p), Json); }
        catch
        {
            // 文件坏了不要直接覆盖，留一份
            try { File.Copy(p, p + ".bad", true); } catch { }
            return null;
        }
    }

    private static void Write(string name, object v)
    {
        lock (Gate)
        {
            var p = Path.Combine(Dir, name);
            var tmp = p + ".tmp";
            File.WriteAllText(tmp, JsonSerializer.Serialize(v, v.GetType(), Json));
            File.Move(tmp, p, true);
        }
    }

    public static void SaveSettings() { Write("settings.json", Settings); Changed?.Invoke(); }
    public static void SaveDictionary() { Write("dictionary.json", Dictionary); Changed?.Invoke(); }
    public static void SaveSnippets() { Write("snippets.json", Snippets); Changed?.Invoke(); }
    public static void SaveHistory() { Write("history.json", History); Changed?.Invoke(); }

    public static void AddHistory(HistoryItem h)
    {
        if (h.Text.Length > 0) LastText = h.Text;
        if (Settings.HistoryDays == 0) { DeleteAudio(h); return; }
        History.Insert(0, h);
        SaveHistory();
        if (h.Mode == Mode.Dictate) Habits.Add(h.Shown);
    }

    public static void Remove(HistoryItem h) { DeleteAudio(h); History.Remove(h); SaveHistory(); }
    public static void ClearHistory() { foreach (var h in History) DeleteAudio(h); History.Clear(); SaveHistory(); }

    public static void Prune()
    {
        if (Settings.HistoryDays <= 0) return;
        var cut = DateTime.Now.AddDays(-Settings.HistoryDays);
        var old = History.Where(h => h.Date < cut).ToList();
        if (old.Count == 0) return;
        foreach (var h in old) { DeleteAudio(h); History.Remove(h); }
        SaveHistory();
    }

    private static void DeleteAudio(HistoryItem h)
    {
        if (h.Audio is null) return;
        try { File.Delete(Path.Combine(Recordings, h.Audio)); } catch { }
    }

    /// <returns>是否是新学到的</returns>
    public static bool Upsert(string word, string note, bool auto)
    {
        word = word.Trim(); note = note.Trim();
        if (word.Length is 0 or > 40) return false;
        if (string.Equals(word, note, StringComparison.OrdinalIgnoreCase)) note = "";
        var w = Dictionary.FirstOrDefault(x => string.Equals(x.Word, word, StringComparison.OrdinalIgnoreCase));
        if (w is null) Dictionary.Insert(0, new DictWord { Word = word, Note = note, Auto = auto });
        else
        {
            if (note.Length == 0 || w.Note.Split('/', '、', ',').Any(n => string.Equals(n.Trim(), note, StringComparison.OrdinalIgnoreCase))) return false;
            w.Note = w.Note.Length == 0 ? note : $"{w.Note} / {note}";
        }
        SaveDictionary();
        return true;
    }
}
