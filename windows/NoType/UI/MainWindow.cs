using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Threading;
using Microsoft.Win32;
using NoType.Core;

namespace NoType.UI;

public sealed class MainWindow : Window
{
    private readonly Controller? _c;
    private readonly ContentControl _page = new();
    private readonly StackPanel _nav = new();
    private string _tab = "home", _find = "", _dict = "all";
    private Mode? _mode;
    private readonly DispatcherTimer _later = new() { Interval = TimeSpan.FromMilliseconds(250) };

    public MainWindow(Controller? c)
    {
        _c = c;
        Title = "noType"; Width = 980; Height = 680; MinWidth = 820; MinHeight = 560; WindowStartupLocation = WindowStartupLocation.CenterScreen; FontFamily = Ui.Font; Background = Ui.Page; UseLayoutRounding = true; Icon = Ui.Logo();
        TextOptions.SetTextFormattingMode(this, TextFormattingMode.Ideal);
        Resources.MergedDictionaries.Add(Ui.Styles);
        _later.Tick += (_, _) => { _later.Stop(); if (Store.Settings.OnboardingDone && !Typing) Render(); };
        Store.Changed += Soon; LocalAsr.Changed += Soon;
        Closing += (_, e) => { e.Cancel = !App.Quitting; Hide(); };
        Render();
    }

    private bool Typing => System.Windows.Input.Keyboard.FocusedElement is TextBox or PasswordBox or ComboBox or ComboBoxItem && IsActive;
    private void Soon() => Dispatcher.BeginInvoke(() => { if (IsVisible) { _later.Stop(); _later.Start(); } });

    public void Go(string tab) { _tab = tab; Render(); }

    public void Render()
    {
        if (!Store.Settings.OnboardingDone) { if (Content is not Onboarding) Content = new Onboarding(() => { Store.Settings.OnboardingDone = true; Store.SaveSettings(); Content = null; Render(); }); return; }
        if (Content is not Grid)
        {
            var g = new Grid(); g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(204) }); g.ColumnDefinitions.Add(new ColumnDefinition());
            var side = new Border { Background = Ui.Side, BorderBrush = Ui.Line, BorderThickness = new Thickness(0, 0, 1, 0), Child = _nav, Padding = new Thickness(12, 22, 12, 14) };
            Grid.SetColumn(_page, 1); g.Children.Add(side); g.Children.Add(_page); Content = g;
        }
        _nav.Children.Clear();
        _nav.Children.Add(Ui.Row(Ui.LogoView(28), Ui.Text("noType", 17, bold: true).At(10)).At(8, 0, 0, 20));
        foreach (var (id, icon, name) in new[] { ("home", "", "首页"), ("history", "", "历史"), ("dict", "", "词典"), ("settings", "", "设置") })
            _nav.Children.Add(Ui.Nav(icon, name, _tab == id, () => Go(id)).At(0, 0, 0, 3));
        var old = (_page.Content as ScrollViewer)?.VerticalOffset ?? 0; var same = (_page.Tag as string) == _tab;
        var body = _tab switch { "history" => HistoryPage(), "dict" => DictPage(), "settings" => SettingsPage(), _ => HomePage() };
        var sv = new ScrollViewer { VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Content = new Border { Child = body, Padding = new Thickness(38, 30, 38, 34), MaxWidth = 860 }, Focusable = false };
        _page.Content = sv; _page.Tag = _tab;
        if (same && old > 0) Dispatcher.BeginInvoke(DispatcherPriority.Loaded, () => sv.ScrollToVerticalOffset(old));
    }

    private static Border Key(string t) => new() { Child = Ui.Text(t, 12.5, bold: true), Background = Ui.Fill, CornerRadius = new CornerRadius(7), Padding = new Thickness(9, 4, 9, 4) };

    private UIElement HomePage()
    {
        var s = Store.Settings; var h = Store.History; var key = s.TalkKeyName;
        var chars = h.Sum(x => x.Shown.Length); var minutes = Math.Max(0, (int)Math.Round(chars / 45.0 - h.Sum(x => x.Seconds) / 60));
        var todo = new List<UIElement>();
        if (s.DeepSeekKey.Length == 0) todo.Add(Ui.Bar(Ui.Text("还差一步：填 DeepSeek key，才会自动整理、翻译和代写"), Ui.Soft("去填", () => Go("settings"))));
        if (s.Engine == Engine.Local && !LocalAsr.Ready) todo.Add(Ui.Bar(Ui.Text(LocalAsr.Status.Length == 0 ? "识别模型还没准备好" : LocalAsr.Status), LocalAsr.Error.Length > 0 || LocalAsr.Status.Length == 0 ? Ui.Soft("重试", () => _ = Quiet(LocalAsr.Prepare())) : null));
        if (_c is { Keys.Running: false }) todo.Add(Ui.Text("快捷键没装上，重启 noType 试试。有的安全软件会拦截", c: Ui.Warn));
        var stats = new System.Windows.Controls.Primitives.UniformGrid { Rows = 1 };
        foreach (var (v, l) in new[] { (chars.ToString("N0"), "说出的字"), (h.Count.ToString("N0"), "次输入"), (minutes.ToString("N0"), "省下的分钟") })
            stats.Children.Add(Ui.Box(Ui.Col(Ui.Text(v, 25, bold: true), Ui.Text(l, 12.5, Ui.Sub).At(0, 3))).At(0, 0, 10));
        var learned = Store.Dictionary.Where(w => w.Auto).OrderByDescending(w => w.Created).ToList();
        var words = new WrapPanel().At(0, 12);
        foreach (var w in learned.Take(8))
        {
            var t = Ui.Text("", 13, wrap: false);
            if (w.Note.Length > 0) t.Inlines.Add(new System.Windows.Documents.Run(w.Note + "  ") { Foreground = Ui.Faint, TextDecorations = TextDecorations.Strikethrough });
            t.Inlines.Add(new System.Windows.Documents.Run(w.Word) { FontWeight = FontWeights.SemiBold });
            words.Children.Add(new Border { Child = t, Background = Ui.Fill, CornerRadius = new CornerRadius(14), Padding = new Thickness(11, 5, 11, 5) }.At(0, 0, 7, 7));
        }
        var grow = $"学会 {learned.Count} 个词" + (s.OccupationTerms.Count > 0 ? $" · {s.Occupation}用词 {s.OccupationTerms.Count} 个" : "");
        DockPanel Use(string k, string n, string d) => Ui.Bar(Ui.Row(Ui.Text(n, bold: true).At(0, 0, 12), Ui.Text(d, 13, Ui.Sub)), Key(k));
        return Ui.Col(
            Ui.Text("按住说，松开就是字。", 28, bold: true), Ui.Text($"在任何程序里按住{key} 说话，松开就打进去", 14, Ui.Sub).At(0, 6, 0, 20),
            todo.Count == 0 ? null : Ui.Group([.. todo]).At(0, 0, 0, 14), stats.At(0, 0, -10, 12),
            Ui.Box(Ui.Col(Ui.Bar(Ui.Row(Ui.Icon("", 15, Ui.Accent), Ui.Text("越用越懂你", 14.5, bold: true).At(8)), Ui.Text(grow, 12.5, Ui.Sub)), learned.Count == 0 ? Ui.Text("出字后直接在原处改掉错字，下次它就会写对。", 13, Ui.Sub).At(0, 10) : words)).At(0, 0, 0, 12),
            Ui.Group(Use(key, "听写", "按住说；或点一下开始，再点一下结束"), Use(key + " + 空格", "随便问", "选中文字说怎么改，或直接提问、代写"), Use(key + " + 右 Shift", "翻译", "说中文，打出" + s.TranslateTarget), Use("Ctrl + Alt + V", "重贴上一条", ""), Use("Esc", "取消", "")));
    }

    private static async Task Quiet(Task t) { try { await t; } catch (UserError) { } }

    private UIElement HistoryPage()
    {
        var p = Ui.Col(Ui.Bar(Ui.Text("历史", 28, bold: true), Store.History.Count == 0 ? null : Ui.Plain("全部删除", () => { if (MessageBox.Show(this, "删除全部历史和录音？删了找不回来。", "noType", MessageBoxButton.OKCancel, MessageBoxImage.Warning) == MessageBoxResult.OK) Store.ClearHistory(); }, Ui.Sub)));
        var box = (Border)Ui.Field("搜索", _find, t => _find = t, enter: Render); p.Children.Add(box.At(0, 14, 0, 12));
        var chips = new WrapPanel(); chips.Children.Add(Ui.Chip("全部", _mode is null, () => { _mode = null; Render(); }));
        foreach (var (m, n) in new[] { (Mode.Dictate, "听写"), (Mode.Ask, "随便问"), (Mode.Translate, "翻译") }) chips.Children.Add(Ui.Chip(n, _mode == m, () => { _mode = m; Render(); }));
        p.Children.Add(chips);
        var list = Store.History.Where(h => (_mode is null || h.Mode == _mode) && (_find.Trim().Length == 0 || (h.Shown + h.Raw).Contains(_find.Trim(), StringComparison.OrdinalIgnoreCase))).Take(200).ToList();
        if (list.Count == 0) p.Children.Add(Ui.Text(Store.History.Count == 0 ? "说过的话会留在这里，只存在这台电脑上。" : "没有找到", c: Ui.Sub).At(4, 40));
        foreach (var day in list.GroupBy(h => h.Date.Date))
        {
            p.Children.Add(Ui.Head(day.Key == DateTime.Today ? "今天" : day.Key == DateTime.Today.AddDays(-1) ? "昨天" : day.Key.ToString("M月d日")));
            p.Children.Add(Ui.Group(day.Select(Row).ToArray()));
        }
        return p;
    }

    private UIElement Row(HistoryItem h)
    {
        var name = h.Mode switch { Mode.Ask => " · 随便问", Mode.Translate => " · 翻译", _ => "" };
        Button? retry = null;
        retry = h.Audio is null ? null : Ui.IconButton("", "用这段录音重新识别", async () =>
        {
            retry!.IsEnabled = false;
            try { await Controller.Retry(h); } catch (UserError e) { MessageBox.Show(this, e.Message, "noType"); }
            Render();
        });
        return Ui.Col(
            Ui.Text(h.Shown.Length == 0 ? "这条没处理成功，点右边的重试" : h.Shown, 14.5, h.Shown.Length == 0 ? Ui.Sub : null),
            h.Learned is { Count: > 0 } ? Ui.Text("记住了：" + string.Join("、", h.Learned), 12.5, Ui.Sub).At(0, 5) : null,
            Ui.Bar(Ui.Text(h.Date.ToString("HH:mm") + (h.App.Length > 0 ? " · " + h.App : "") + name, 12.5, Ui.Faint),
                Ui.IconButton("", "复制", () => _ = TextIO.Copy(h.Shown)), Ui.IconButton("", "改错字", () => Fix(h)), retry, Ui.IconButton("", "删除", () => Store.Remove(h))).At(0, 6));
    }

    private Window Sheet(string title, double width) => new() { Title = title, Owner = this, Width = width, SizeToContent = SizeToContent.Height, WindowStartupLocation = WindowStartupLocation.CenterOwner, ResizeMode = ResizeMode.NoResize, ShowInTaskbar = false, Background = Ui.Page, FontFamily = Ui.Font };

    private void Fix(HistoryItem h)
    {
        var w = Sheet("改错字", 520);
        var t = new TextBox { Text = h.Shown, TextWrapping = TextWrapping.Wrap, AcceptsReturn = true, MinHeight = 120, MaxHeight = 300, FontSize = 14.5, Padding = new Thickness(12), BorderBrush = Ui.Line, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
        w.Content = Ui.Col(Ui.Text("改成你想要的样子", 18, bold: true), Ui.Text("改过的人名、术语会记进词典，下次就不会错。", 13, Ui.Sub).At(0, 5, 0, 14), t, h.Raw.Length > 0 && h.Raw != h.Text ? Ui.Text("原话：" + h.Raw, 12.5, Ui.Sub).At(0, 10) : null,
            Ui.Primary("保存", () => { w.Close(); _ = Learning.Correct(h, h.Text, t.Text); }).At(0, 18)).At(24, 22, 24, 24);
        w.ShowDialog();
    }

    private UIElement DictPage()
    {
        var snip = _dict == "snip";
        var p = Ui.Col(Ui.Bar(Ui.Text("词典", 28, bold: true), snip ? null : Ui.Soft("粘贴一串词", () => _ = Paste()), Ui.Primary("添加", Add).At(10)));
        var chips = new WrapPanel().At(0, 16, 0, 4);
        foreach (var (id, n) in new[] { ("all", "全部"), ("auto", "自动学到"), ("manual", "手动添加"), ("snip", "快捷短语") }) chips.Children.Add(Ui.Chip(n, _dict == id, () => { _dict = id; Render(); }));
        p.Children.Add(chips);
        UIElement[] rows = snip
            ? Store.Snippets.Select(x => (UIElement)Ui.Bar(Ui.Col(Ui.Text(x.Trigger, bold: true), Ui.Text(x.Expansion, 13, Ui.Sub).At(0, 3)), Ui.IconButton("", "删除", () => { Store.Snippets.Remove(x); Store.SaveSnippets(); }))).ToArray()
            : Store.Dictionary.Where(w => _dict == "all" || w.Auto == (_dict == "auto")).Take(400).Select(w => (UIElement)Ui.Bar(Ui.Col(Ui.Text(w.Word), w.Note.Length > 0 ? Ui.Text("常被听成：" + w.Note, 12.5, Ui.Sub).At(0, 3) : null), w.Auto ? Ui.Text("自动", 12, Ui.Sub) : null, Ui.IconButton("", "删除", () => { Store.Dictionary.Remove(w); Store.SaveDictionary(); }))).ToArray();
        p.Children.Add(rows.Length > 0 ? Ui.Group(rows) : Ui.Text(snip ? "设好「我的邮箱」，以后说这四个字就直接出完整邮箱。" : "总被听错的人名、品牌、术语加进来，就不会再写错。", c: Ui.Sub).At(4, 30));
        return p;
    }

    private async Task Paste()
    {
        var have = Store.Dictionary.Select(w => w.Word.ToLowerInvariant()).ToHashSet(); string t;
        try { t = Clipboard.GetText(); } catch { t = ""; }
        var add = t.Split(['\n', '\r', ',', '，', '、', ';', '；', '\t']).Select(x => x.Trim()).Where(x => x.Length is > 0 and <= 20 && have.Add(x.ToLowerInvariant())).Take(2000).ToList();
        await Task.Yield();
        if (add.Count == 0) { MessageBox.Show(this, "剪贴板里没有新词。先复制一串词，每行一个，再点这里。", "noType"); return; }
        if (MessageBox.Show(this, $"加入 {add.Count} 个词？\n{string.Join("、", add.Take(12))}{(add.Count > 12 ? "……" : "")}", "noType", MessageBoxButton.OKCancel) != MessageBoxResult.OK) return;
        Store.Dictionary.InsertRange(0, add.Select(x => new DictWord { Word = x })); Store.SaveDictionary();
    }

    private void Add()
    {
        var snip = _dict == "snip"; string a = "", b = ""; var w = Sheet(snip ? "添加快捷短语" : "添加新词", 440);
        void Save() { if (a.Trim().Length == 0 || (snip && b.Trim().Length == 0)) return; if (snip) { Store.Snippets.RemoveAll(x => x.Trigger == a.Trim()); Store.Snippets.Insert(0, new Snippet { Trigger = a.Trim(), Expansion = b.Trim() }); Store.SaveSnippets(); } else Store.Upsert(a, b, false); w.Close(); }
        w.Content = Ui.Col(Ui.Field(snip ? "你会怎么说，比如：我的邮箱" : "正确写法", "", t => a = t), Ui.Field(snip ? "展开成什么" : "常被听成什么（可不填）", "", t => b = t, enter: Save).At(0, 10, 0, 18), Ui.Primary("添加", Save)).At(24, 22, 24, 24);
        w.ShowDialog();
    }

    private static readonly (string, string)[] Langs = [("zh", "中文"), ("en", "英语"), ("ja", "日语"), ("ko", "韩语"), ("fr", "法语"), ("de", "德语"), ("es", "西班牙语"), ("pt", "葡萄牙语"), ("it", "意大利语"), ("nl", "荷兰语"), ("pl", "波兰语"), ("el", "希腊语"), ("vi", "越南语"), ("ar", "阿拉伯语")];

    private UIElement SettingsPage()
    {
        var s = Store.Settings; void Set(Action a) { a(); Store.SaveSettings(); }
        DockPanel Pick(string t, IEnumerable<(string, string)> o, string cur, Action<string> set, string? sub = null) => Ui.Bar(sub is null ? Ui.Text(t) : Ui.Col(Ui.Text(t), Ui.Text(sub, 12, Ui.Sub).At(0, 3)), Ui.Pick(o, cur, v => Set(() => set(v))));
        var targets = new[] { "英语", "简体中文", "繁体中文", "日语", "韩语", "法语", "德语", "西班牙语", "葡萄牙语", "意大利语", "俄语", "阿拉伯语", "越南语", "泰语" }.Select(x => (x, x));
        return Ui.Col(Ui.Text("设置", 28, bold: true),
            Ui.Head("说话"), Ui.Group(
                Pick("说话键", [("RAlt", "右 Alt（默认）"), ("RCtrl", "右 Ctrl"), ("F8", "F8"), ("F9", "F9")], s.TalkKey, v => s.TalkKey = v, "加空格是随便问，加右 Shift 是翻译"),
                Pick("我说的语言", Langs, s.Language, v => s.Language = v), Pick("翻译成", targets, s.TranslateTarget, v => s.TranslateTarget = v),
                Pick("麦克风", Recorder.Devices().Select(d => (d.id.ToString(), d.name)).Prepend(("-1", "跟随系统")), s.Microphone.ToString(), v => s.Microphone = int.Parse(v)),
                Ui.Toggle("提示音", null, s.Sounds, v => Set(() => s.Sounds = v)), Ui.Toggle("说话时静音电脑上的其他声音", null, s.MuteBackground, v => Set(() => s.MuteBackground = v))),
            Ui.Head("AI 整理（DeepSeek）"), Ui.Box(new KeyEditor()),
            Ui.Head("你的职业（可不填，用来听准专业词）"), Ui.Box(new JobEditor()),
            Habits.CanImport ? Ui.Head("常用词") : null, Habits.CanImport ? Ui.Box(Learn()) : null,
            Ui.Head("整理"), Ui.Group(Ui.Toggle("去口头语、合并重复的话、处理改口、加标点", null, s.Polish, v => Set(() => s.Polish = v)), Ui.Toggle("多个要点自动分点", null, s.AutoFormat, v => Set(() => s.AutoFormat = v)),
                Ui.Toggle("参考当前窗口的内容", "帮助认准人名和项目名。窗口里的文字只在这台电脑上比对，标题会发给 DeepSeek", s.UseContext, v => Set(() => s.UseContext = v)), Ui.Toggle("改过的错字自动记进词典", "出字后一分半钟内会看那个输入框有没有被你改过", s.AutoLearn, v => Set(() => s.AutoLearn = v)),
                Ui.Field("对文风的要求，比如：微信里句末不加句号", s.StyleRule, v => { s.StyleRule = v; Store.SaveSettings(); })),
            Ui.Head("语音识别"), Ui.Group(
                Pick("在哪里识别", [("Local", "这台电脑（录音不上传）"), ("Cloud", "Cohere 云端")], s.Engine.ToString(), v => { s.Engine = Enum.Parse<Engine>(v); if (s.Engine == Engine.Local) _ = Quiet(LocalAsr.Prepare()); }),
                s.Engine == Engine.Local ? Ui.Bar(Ui.Text(LocalAsr.Status.Length == 0 ? "未加载" : LocalAsr.Status, 13, Ui.Sub), LocalAsr.Ready || (LocalAsr.Error.Length == 0 && LocalAsr.Status.Length > 0) ? null : Ui.Soft("重试", () => _ = Quiet(LocalAsr.Prepare()))) : Ui.Field("Cohere API key", s.CohereKey, v => { s.CohereKey = v; Store.SaveSettings(); }, true),
                s.Engine == Engine.Local ? Ui.Field("模型下载慢？在这里填 GitHub 加速地址", s.ModelMirror, v => { s.ModelMirror = v; Store.SaveSettings(); }) : null),
            Ui.Head("其他"), Ui.Group(
                Ui.Toggle("开机自动启动", null, Startup, v => Startup = v),
                Pick("历史保留", [("-1", "永久"), ("365", "1 年"), ("30", "1 个月"), ("7", "1 周"), ("1", "1 天"), ("0", "不保存")], s.HistoryDays.ToString(), v => { s.HistoryDays = int.Parse(v); Store.Prune(); }),
                Ui.Bar(Ui.Text("重新看一遍引导"), Ui.Soft("打开", () => { s.OnboardingStep = 0; s.OnboardingDone = false; Store.SaveSettings(); Render(); })),
                Ui.Bar(Ui.Text($"noType {typeof(App).Assembly.GetName().Version?.ToString(3)}", c: Ui.Sub), Ui.Plain("开源代码和更新", () => Controller.Open("https://github.com/Yohann1024/noType/releases")))));
    }

    private static UIElement Learn()
    {
        var note = Ui.Text(Habits.Imported ? "已经学过，可以再学一次更新。" : "用过 Typeless 的话，可以先学会你常说的词。只在这台电脑上数词，不上传，也不改动它的文件。", 13, Ui.Sub); Button? b = null;
        b = Ui.Soft("从 Typeless 历史学习", async () =>
        {
            b!.IsEnabled = false; note.Text = "正在学…"; var n = 0;
            try { n = await Task.Run(() => Habits.Import()); } catch (Exception e) { App.Log(e); }
            note.Text = n > 0 ? $"学到 {n} 个常用词，下次说话就会用上。" : "没读到可以学的内容。"; b.IsEnabled = true;
        });
        return Ui.Bar(note, b);
    }

    private const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
    private static bool Startup
    {
        get { using var k = Registry.CurrentUser.OpenSubKey(RunKey); return k?.GetValue("noType") is not null; }
        set { using var k = Registry.CurrentUser.CreateSubKey(RunKey); if (value) k.SetValue("noType", $"\"{Environment.ProcessPath}\" --background"); else k.DeleteValue("noType", false); }
    }
}

/// <summary>填 key，当场测能不能用（设置和引导共用）</summary>
public sealed class KeyEditor : UserControl
{
    public KeyEditor(Action? changed = null)
    {
        var s = Store.Settings; var r = Ui.Text("", 13).At(0, 10); r.Visibility = Visibility.Collapsed; Button? test = null;
        test = Ui.Soft("测一下能不能用", async () =>
        {
            test!.IsEnabled = false; r.Visibility = Visibility.Visible; r.Foreground = Ui.Sub; r.Text = "正在测…";
            try { await Ai.Chat("只回复：好", "测试", s, fast: true); r.Text = "可以用了"; r.Foreground = Ui.Ink; _ = Learning.RefreshTerms(); }
            catch (UserError e) { r.Text = e.Message; r.Foreground = Ui.Warn; }
            test.IsEnabled = true;
        });
        Content = Ui.Col(Ui.Field("粘贴 DeepSeek API key", s.DeepSeekKey, v => { s.DeepSeekKey = v; Store.SaveSettings(); changed?.Invoke(); }, true),
            Ui.Bar(Ui.Plain("去哪里拿 key", () => Controller.Open("https://platform.deepseek.com/api_keys")), test).At(0, 10), r);
        ((Button)((DockPanel)((StackPanel)Content).Children[1]).Children[1]).HorizontalAlignment = HorizontalAlignment.Left;
    }
}

/// <summary>职业：点常见的，或自己写</summary>
public sealed class JobEditor : UserControl
{
    private readonly StackPanel _below = new();
    private string _draft = Store.Settings.Occupation;
    public JobEditor()
    {
        Content = Ui.Col(Ui.Field("比如：短视频运营、牙科医生", _draft, v => _draft = v, enter: Save), _below);
        Draw();
        Action h = () => Dispatcher.BeginInvoke(Draw);
        Loaded += (_, _) => { Store.Changed += h; }; Unloaded += (_, _) => { Store.Changed -= h; if (_draft.Trim() != Store.Settings.Occupation) Save(); };
    }
    private void Save() { Store.Settings.Occupation = _draft.Trim(); Store.SaveSettings(); Draw(); _ = Learning.RefreshTerms(); }
    private void Draw()
    {
        var s = Store.Settings; _below.Children.Clear();
        var jobs = new WrapPanel().At(0, 12);
        foreach (var j in Learning.Jobs) jobs.Children.Add(Ui.Chip(j, s.Occupation == j, () => { _draft = s.Occupation == j ? "" : j; ((TextBox)((Border)((StackPanel)Content).Children[0]).Tag).Text = _draft; Save(); }));
        _below.Children.Add(jobs);
        if (Learning.Busy) _below.Children.Add(Ui.Text("正在准备行业词…", 13, Ui.Sub).At(0, 6));
        else if (s.Occupation.Length > 0 && s.DeepSeekKey.Length == 0) _below.Children.Add(Ui.Text("填好 DeepSeek key 后，会自动准备这一行的专业词。", 13, Ui.Sub).At(0, 6));
        else if (Learning.NeedsTerms) _below.Children.Add(Ui.Plain("行业词没准备好，点这里重试", () => _ = Learning.RefreshTerms()));
        else if (s.OccupationTerms.Count > 0)
        {
            _below.Children.Add(Ui.Text($"已准备 {s.OccupationTerms.Count} 个行业词，点一下可以去掉", 13, Ui.Sub).At(0, 6, 0, 9));
            var w = new WrapPanel();
            foreach (var t in s.OccupationTerms.ToList()) { var b = Ui.Chip(t, false, () => { s.OccupationTerms.Remove(t); Store.SaveSettings(); }); ((TextBlock)b.Content).FontSize = 12; b.Padding = new Thickness(10, 4, 10, 4); w.Children.Add(b); }
            _below.Children.Add(w);
        }
    }
}
