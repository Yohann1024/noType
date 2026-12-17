using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;

namespace NoType.Core;

/// <summary>用户的常用词表：从听写历史里数出来的，只有词和次数，存在本机</summary>
public static class Habits
{
    private static readonly object Gate = new();
    private static Dictionary<string, int> _imported = [], _spoken = [];
    private static string _file = "";

    public static Dictionary<string, int> Counts
    {
        get { lock (Gate) { var o = new Dictionary<string, int>(_imported); foreach (var (w, n) in _spoken) o[w] = o.GetValueOrDefault(w) + n; return o; } }
    }
    public static bool Imported { get { lock (Gate) return _imported.Count > 0; } }

    public static void Load(string file, List<string> texts)
    {
        _file = file;
        Task.Run(() =>
        {
            Dictionary<string, int> old = [];
            try { if (File.Exists(file)) old = JsonSerializer.Deserialize<Dictionary<string, int>>(File.ReadAllText(file)) ?? []; } catch (Exception e) when (e is JsonException or IOException) { }
            var now = HabitWords.Count(texts);
            lock (Gate) { _imported = old; _spoken = now; }
        });
    }

    public static void Add(string text) => Task.Run(() =>
    {
        var n = HabitWords.Count([text]);
        lock (Gate) foreach (var (w, c) in n) _spoken[w] = _spoken.GetValueOrDefault(w) + c;
    });

    // —— 从 Typeless 学：用系统自带的 winsqlite3 只读打开它在本机的历史，不复制原文，不改动它的文件 ——

    public static readonly string TypelessDb = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Typeless", "typeless.db");
    public static bool CanImport => File.Exists(TypelessDb);

    [DllImport("winsqlite3")] private static extern int sqlite3_open_v2(byte[] file, out nint db, int flags, nint vfs);
    [DllImport("winsqlite3")] private static extern int sqlite3_close(nint db);
    [DllImport("winsqlite3")] private static extern int sqlite3_prepare_v2(nint db, byte[] sql, int n, out nint st, nint tail);
    [DllImport("winsqlite3")] private static extern int sqlite3_step(nint st);
    [DllImport("winsqlite3")] private static extern nint sqlite3_column_text(nint st, int i);
    [DllImport("winsqlite3")] private static extern int sqlite3_finalize(nint st);
    private static byte[] Z(string s) => Encoding.UTF8.GetBytes(s + "\0");

    /// <returns>学到的词数</returns>
    public static int Import(string? path = null)
    {
        var texts = new List<string>();
        if (sqlite3_open_v2(Z(path ?? TypelessDb), out var db, 1, 0) != 0) { sqlite3_close(db); return 0; }
        try
        {
            foreach (var table in new[] { "history_v2", "history" })
            {
                if (texts.Count > 0) break;
                if (sqlite3_prepare_v2(db, Z($"select refined_text from {table} where mode='voice_transcript' and length(refined_text) between 2 and 3000"), -1, out var st, 0) == 0)
                    while (sqlite3_step(st) == 100) if (Marshal.PtrToStringUTF8(sqlite3_column_text(st, 0)) is { } t) texts.Add(t);
                sqlite3_finalize(st);
            }
        }
        finally { sqlite3_close(db); }
        var n = HabitWords.Count(texts).Where(x => x.Value >= 3).ToDictionary(x => x.Key, x => x.Value);
        if (n.Count == 0) return 0;
        lock (Gate) _imported = n;
        if (_file.Length > 0) File.WriteAllText(_file, JsonSerializer.Serialize(n));
        return n.Count;
    }
}
