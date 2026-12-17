using System.Diagnostics;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using NoType.Core;
using NoType.UI;

namespace NoType;

/// <summary>自动测试：noType.exe --test 输出目录 [--model]。在 GitHub 的 Windows 机器上跑</summary>
internal static class SelfTest
{
    private static StreamWriter _log = null!;
    private static int _bad;
    private static void Check(string name, bool ok, string? info = null) { _log.WriteLine($"{(ok ? "通过" : "失败")} {name}{(info is null ? "" : "：" + info)}"); _log.Flush(); if (!ok) _bad++; }

    public static int Run(string[] a)
    {
        var dir = Path.GetFullPath(a[0]); Directory.CreateDirectory(dir);
        Environment.SetEnvironmentVariable("NOTYPE_DATA", Path.Combine(dir, "data"));
        _log = new StreamWriter(Path.Combine(dir, "result.txt"));
        var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
        app.Dispatcher.BeginInvoke(async () =>
        {
            try { await All(dir, a.Contains("--model")); } catch (Exception e) { Check("没有异常", false, e.ToString()); }
            _log.WriteLine(_bad == 0 ? "全部通过" : $"{_bad} 项失败"); _log.Close();
            app.Shutdown(_bad == 0 ? 0 : 1);
        });
        return app.Run();
    }

    private static async Task All(string dir, bool model)
    {
        Store.Load();
        // 存取和 key 加密
        Store.Settings.DeepSeekKey = "secret-demo"; Store.SaveSettings();
        var raw = File.ReadAllText(Path.Combine(Store.Dir, "settings.json")); Store.Load();
        Check("key 加密保存", !raw.Contains("secret-demo") && Store.Settings.DeepSeekKey == "secret-demo");
        // 读音比对
        DictWord[] names = [new() { Word = "王小明" }, new() { Word = "陈静" }];
        Check("同音人名能挑出来", SoundMatch.Relevant(names, "让王晓鸣看一下").Count == 1 && SoundMatch.Relevant(names, "问问陈竞").Count == 1);
        Check("无关的话不带人名", SoundMatch.Relevant(names, "今天天气不错").Count == 0);
        // 口令和短句
        Check("按回车口令", Pipeline.TrailingEnter("你先看一下，按回车。") == "你先看一下" && Pipeline.TrailingEnter("输入完之后按回车。") is null);
        Check("短句直出", Pipeline.Quick("好的。", []) == "好的" && Pipeline.Quick("不对不对", []) is null && Pipeline.Quick("陈竞来了", names) is null);
        Check("纠错定位", CorrectionWatch.Span("前文用 Cohere 转写后文", "前文", "后文") == "用 Cohere 转写");
        Check("提示词完整", Prompts.Dictate("wechat", "", [], [], Store.Settings) is var p && p.Contains("即时聊天") && p.Contains("自动分点列表") && !p.Contains("{{"));
        Store.Settings.DeepSeekKey = "";
        var o = await Pipeline.Produce("明天下午三点开会", Mode.Dictate, "x", "", "", "", Store.Settings, [], []);
        Check("没 key 也能出原话", o.Text == "明天下午三点开会" && o.Warning is not null);

        // 分词、常用词、改动检查
        var cutUp = WordBreak.Split("之后查看详情").Select(x => "之后查看详情".Substring(x.start, x.len)).ToList();
        Check("系统分词可用", WordBreak.Ready && cutUp.Contains("查看"), string.Join("|", cutUp));
        var count = HabitWords.Count(Enumerable.Repeat("客户已付定金，去 CRM 点查看详情。", 8)); var hs = HabitWords.Hints("销售点击以负定金,在CM里点查看行情", count, []);
        Check("听错的地方能挑出来", hs.Contains(new("以负", "已付")) && hs.Contains(new("CM", "CRM")), string.Join(" ", hs.Select(h => h.Heard + "→" + h.Word)));
        var (fixedText, left) = HabitWords.Settle("销售点击以负定金", [new("以负", "已付"), new("点击", "天机")], [-0.1, -20], count, []);
        Check("同音的直接换", fixedText == "销售点击已付定金" && left.Count == 0, fixedText);
        string G(string a, string b, string seen = "") => EditGuard.Check(a, b, [], seen);
        Check("整句被删会补回", G("这个今天能发出去不,没有烟了,好着急啊。", "今天能发出去不，好着急啊") == "今天能发出去不，没有烟了，好着急啊");
        Check("硬换词会退回", G("视频分析里面定金列表基本没变", "视频分析里面，定价列表基本没变") == "视频分析里面，定金列表基本没变");
        Check("重复合并不算删", G("你直接内置就行了,内置几关就可以了", "你直接内置几关就行") == "你直接内置几关就行");
        Check("改口和数字写法放行", G("下午三点,不对,四点开会,平均零点零五秒", "下午 4 点开会，平均 0.05 秒") == "下午 4 点开会，平均 0.05 秒");
        Check("窗口里的英文名放行", G("这个Tab软件有发布吗", "这个 noType 软件有发布吗", "noType - 文档").Contains("noType"));
        Check("带引号的回答不露代码", Pipeline.Salvage("{\"type\":\"answer\",\"content\":\"是\"毛诗\"的发祥地\"}") == new Output(Kind.Answer, "是\"毛诗\"的发祥地"));
        Check("去重复的规则在", Prompts.Dictate("x", "", [], [], Store.Settings, [new("行情", "详情")], ["CRM"]) is var pp && pp.Contains("同一个意思只说一遍") && pp.Contains("「行情」可能是「详情」") && pp.Contains("CRM") && !pp.Contains("\\("));
        // 停顿判断：3 秒声音 + 0.5 秒安静
        var talk = new byte[32000 * 35 / 10]; for (var i = 0; i < 48000; i++) BitConverter.TryWriteBytes(talk.AsSpan(i * 2), (short)(6000 * Math.Sin(i * 0.1)));
        Check("停顿能认出来", Recorder.Pause(talk) is > 0 && Recorder.Pause(talk[..96000]) is null);

        // 快捷键状态机
        var ev = new List<string>(); var k = new Hotkeys(Dispatcher.CurrentDispatcher);
        k.Start += m => ev.Add("start"); k.Switch += m => ev.Add("switch" + m); k.HandsFree += () => ev.Add("free"); k.Finish += () => ev.Add("finish"); k.Cancel += s => ev.Add("cancel" + s);
        async Task<string> Play(params (uint vk, bool down, int wait)[] keys) { ev.Clear(); foreach (var (vk, d, w) in keys) { k.Handle(vk, 0, d); if (w > 0) await Task.Delay(w); } await Task.Delay(40); k.Reset(); return string.Join(",", ev); }
        Check("按住说", await Play((0xA5, true, 450), (0xA5, false, 0)) is "start,finish");
        Check("轻点免提再点结束", await Play((0xA5, true, 50), (0xA5, false, 60), (0xA5, true, 20), (0xA5, false, 0)) is "start,free,finish");
        Check("随便问", await Play((0xA5, true, 60), (0x20, true, 30), (0x20, false, 10), (0xA5, false, 60), (0xA5, true, 10), (0xA5, false, 0)) is "start,switchAsk,free,finish");
        Check("翻译", await Play((0xA5, true, 60), (0xA1, true, 30), (0xA1, false, 10), (0xA5, false, 0)) is "start,switchTranslate,free");
        Check("Esc 取消", await Play((0xA5, true, 50), (0xA5, false, 50), (0x1B, true, 10), (0x1B, false, 0)) is "start,free,cancelFalse");
        k.Processing = true; Check("整理中也能按", await Play((0xA5, true, 50), (0xA5, false, 0)) is "start,free"); k.Processing = false;
        Check("监听能装上", k.Install()); k.Dispose();

        // 真的往一个输入框里打字
        var box = new TextBox { Width = 400, Height = 80, AcceptsReturn = true }; var w = new Window { Content = box, Width = 460, Height = 160, Title = "测试窗口", Topmost = true };
        w.Show(); w.Activate(); box.Focus(); await Task.Delay(600);
        await TextIO.Copy("原来的剪贴板"); var note = await TextIO.Insert("测试上屏：Hello 你好\n第二行", 0); await Task.Delay(600);
        var front = Native.GetForegroundWindow() == new System.Windows.Interop.WindowInteropHelper(w).Handle;
        if (front) Check("文字打进输入框", box.Text.Replace("\r\n", "\n") == "测试上屏：Hello 你好\n第二行", box.Text + note); else _log.WriteLine("跳过 上屏测试：这台机器不给前台焦点");
        await Task.Delay(1200); Check("剪贴板还原", Clipboard.GetText() == "原来的剪贴板");
        if (front) { var f = await TextIO.Focused(); Check("能读到输入框", f is not null && f.Value.text.Contains("Hello")); box.SelectAll(); await Task.Delay(100); Check("能读到选中的文字", (await TextIO.Selected()).Contains("第二行")); }
        var seen = await TextIO.Visible(new System.Windows.Interop.WindowInteropHelper(w).Handle); Check("能读窗口文字", seen is not null, $"{seen?.Length} 字");
        w.Close();

        // 界面截图
        var s = Store.Settings; s.DeepSeekKey = "demo"; s.Occupation = s.OccupationTermsFor = "产品经理"; s.OccupationTerms = ["PRD", "灰度发布", "埋点", "DAU", "留存", "A/B 测试", "转化漏斗", "需求评审"];
        Store.Dictionary.AddRange([new() { Word = "Cohere", Note = "口黑儿", Auto = true }, new() { Word = "输入框", Note = "树框", Auto = true }, new() { Word = "noType" }]);
        Store.Snippets.Add(new() { Trigger = "我的邮箱", Expansion = "name@example.com" });
        Store.History.AddRange([new() { Text = "明天下午 4 点开会，记得带上合同。", Raw = "那个明天下午三点哦不对四点开会", App = "WeChat", Seconds = 6, Learned = ["Cohere"], Audio = "a.wav" }, new() { Text = "I'll be there in about 10 minutes.", Mode = Mode.Translate, App = "Teams", Seconds = 3 }, new() { Text = "今天要做三件事：\n1. 把接口修好\n2. 先发版\n3. 再补单测", App = "Code", Seconds = 12, Date = DateTime.Now.AddDays(-1) }]);
        var main = new MainWindow(null) { ShowActivated = false }; main.Show();
        for (var i = 0; i <= 4; i++) { s.OnboardingStep = i; main.Content = null; main.Render(); await Shot(main, dir, "guide" + i); }
        s.OnboardingDone = true; main.Content = null;
        foreach (var t in new[] { "home", "history", "dict", "settings" }) { main.Go(t); await Shot(main, dir, t); }
        if (Find<ScrollViewer>(main) is { } sv) { sv.ScrollToEnd(); await Shot(main, dir, "settings2"); }
        if (Find<ComboBox>(main) is { } cb) { cb.IsDropDownOpen = true; await Task.Delay(400); Check("下拉框能展开", cb.IsDropDownOpen && cb.Items.Count > 1); cb.IsDropDownOpen = false; }
        App.Quitting = true; main.Close();
        var ov = new Overlay(); var win = (Window)typeof(Overlay).GetField("_w", System.Reflection.BindingFlags.NonPublic | System.Reflection.BindingFlags.Instance)!.GetValue(ov)!;
        ov.Recording(Mode.Dictate, false); foreach (var v in new[] { .02f, .05f, .08f, .1f, .07f, .04f, .09f, .06f, .03f, .08f }) ov.Level(v); await Shot(win, dir, "pill_rec", 400);
        var pill = (FrameworkElement)win.Content; Check("悬浮条可见", win.IsVisible && pill.Opacity > 0.9 && pill.ActualWidth > 100 && win.Left >= 0, $"{pill.ActualWidth:F0}x{pill.ActualHeight:F0} 透明度 {pill.Opacity:F2} 位置 {win.Left:F0},{win.Top:F0}");
        ov.Recording(Mode.Translate, true); foreach (var v in new[] { .02f, .05f, .08f, .1f, .07f }) ov.Level(v); await Shot(win, dir, "pill_free", 200);
        ov.Thinking(Mode.Dictate); await Shot(win, dir, "pill_think", 300); ov.Message("没听清，再说一次", true, 9); await Shot(win, dir, "pill_msg", 200);
        ov.Learned(new() { Word = "Cohere", Wrong = "口黑儿", Total = 5 }); await Shot(win, dir, "pill_learn1", 600); await Shot(win, dir, "pill_learn2", 1400); ov.Hide();
        var ans = new AnswerWindow("黑洞是怎么形成的", "黑洞通常由大质量恒星在耗尽核燃料后坍缩形成：当质量足够大时，引力会压垮一切支撑，连光也逃不出去。", 0); ans.Show(); await Shot(ans, dir, "answer"); ans.Close();

        if (!model) return;
        // 下载真实模型并识别
        var sw = Stopwatch.StartNew(); var lastS = "";
        LocalAsr.Changed += () => { var t = LocalAsr.Status.Split(' ')[0]; if (t != lastS) { lastS = t; lock (_log) { _log.WriteLine($"  {sw.Elapsed.TotalSeconds:F0}s {t}"); _log.Flush(); } } };
        await LocalAsr.Prepare(); Check("模型下载并加载", LocalAsr.Ready, $"{sw.Elapsed.TotalSeconds:F0} 秒");
        foreach (var f in Directory.GetFiles(Path.Combine(AppContext.BaseDirectory), "test_*.wav").Concat(Directory.GetFiles(Environment.CurrentDirectory, "test_*.wav")).Distinct())
        {
            var x = Recorder.Floats(Recorder.ReadPcm(f)); sw.Restart(); var t = await LocalAsr.Transcribe(x, Path.GetFileName(f).Contains("_en") ? "en" : "zh", false, default);
            Check($"识别 {Path.GetFileName(f)}", t.Length > 4, $"{x.Length / 16000.0:F1} 秒录音用时 {sw.ElapsedMilliseconds} 毫秒，{Environment.ProcessorCount} 核 → {t}");
        }
        {
            // 核对：把原句里的词换成同音字，录音应该更像原来的
            var f = Directory.GetFiles(Environment.CurrentDirectory, "test_zh10.wav").First(); var x = Recorder.Floats(Recorder.ReadPcm(f));
            using var cm = new CohereModel(LocalAsr.Dir); var t = cm.Transcribe(x); var han = System.Text.RegularExpressions.Regex.Match(t, "[一-鿿]{2}").Value;
            sw.Restart(); var sc = cm.Score([new(han, han), new(han, "苹果"), new("不存在的词", "x")]);
            Check("录音核对", Math.Abs(sc[0]) < 1.5 && sc[1] < -6 && sc[2] <= -99, $"{han}：原词 {sc[0]}，乱换 {sc[1]}，用时 {sw.ElapsedMilliseconds} 毫秒");
            var lh = await LocalAsr.Listen(x, "zh", false, [], "", default); Check("完整识别流程", lh.Text.Length > 4, lh.Text);
        }
        Check("静音不瞎编", (await LocalAsr.Transcribe(new float[16000 * 3], "zh", false, default)).Trim().Length < 6);
        _log.WriteLine($"CPU VNNI：{System.Runtime.Intrinsics.X86.AvxVnni.IsSupported || System.Runtime.Intrinsics.X86.Avx512F.IsSupported}，{Environment.GetEnvironmentVariable("PROCESSOR_IDENTIFIER")}");
        _log.WriteLine($"内存 {Process.GetCurrentProcess().WorkingSet64 / 1_000_000} MB");
    }

    private static T? Find<T>(DependencyObject o) where T : DependencyObject
    {
        for (var i = 0; i < VisualTreeHelper.GetChildrenCount(o); i++) { var c = VisualTreeHelper.GetChild(o, i); if (c is T t || (t = Find<T>(c)!) is not null) return t; }
        return null;
    }

    private static async Task Shot(Window w, string dir, string name, int wait = 500)
    {
        await Task.Delay(wait); await w.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
        var r = new RenderTargetBitmap((int)(w.ActualWidth * 1.5), (int)(w.ActualHeight * 1.5), 144, 144, PixelFormats.Pbgra32); var v = new DrawingVisual();
        using (var c = v.RenderOpen()) c.DrawRectangle(w.AllowsTransparency ? Ui.B(0xBCD3EE) : w.Background, null, new Rect(0, 0, w.ActualWidth, w.ActualHeight));
        r.Render(v); r.Render((Visual)VisualTreeHelper.GetChild(w, 0)); var e = new PngBitmapEncoder(); e.Frames.Add(BitmapFrame.Create(r)); await using var o = File.Create(Path.Combine(dir, name + ".png")); e.Save(o);
    }
}
