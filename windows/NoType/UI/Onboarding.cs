using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Threading;
using NoType.Core;

namespace NoType.UI;

/// <summary>首次引导：一屏一件事，中途退出下次接着走</summary>
public sealed class Onboarding : UserControl
{
    private const int Last = 4;
    private readonly Action _done;
    private readonly ContentControl _body = new();
    private readonly DispatcherTimer _tick = new() { Interval = TimeSpan.FromMilliseconds(600) };
    private TextBlock? _engine;
    private Button? _next;

    public Onboarding(Action done)
    {
        _done = done; Content = _body; Background = Ui.Page;
        _tick.Tick += (_, _) => Refresh();
        Loaded += (_, _) => { _tick.Start(); if (Store.Settings.Engine == Engine.Local) _ = Prepare(); };
        Unloaded += (_, _) => _tick.Stop();
        Draw();
    }

    // 趁用户看引导时就把模型下好
    private static async Task Prepare() { try { await LocalAsr.Prepare(); } catch (UserError) { } }
    private int Step { get => Math.Clamp(Store.Settings.OnboardingStep, 0, Last); set { Store.Settings.OnboardingStep = Math.Clamp(value, 0, Last); Store.SaveSettings(); Draw(); } }

    private void Refresh()
    {
        if (_engine is not null) _engine.Text = LocalAsr.Status;
        if (_next is not null && Step == 2) _next.IsEnabled = Store.Settings.DeepSeekKey.Length > 0;
    }

    private void Draw()
    {
        var key = Store.Settings.TalkKeyName; _engine = null;
        var (title, text) = Step switch
        {
            0 => ("按住说，\n松开就是字。", $"在任何程序里按住{key} 说话，松开就打进去。口头语、说错改口，都会自动整理好。"),
            1 => ("试试麦克风", "说两句话，看到条子在跳就行。"),
            2 => ("让它把话整理成文字", "整理、翻译和代写用的是你自己的 DeepSeek 账号。跳过也能用，但出来的是没整理过的原话。"),
            3 => ("你是做什么的？", "告诉我你的行业，专业词会写得更准。不想填就跳过，以后在设置里也能填。"),
            _ => ("说一句试试", $"点一下下面的框，按住{key}，念这句话，松开。"),
        };
        UIElement? mid = Step switch
        {
            0 => _engine = Ui.Text(LocalAsr.Status, 13, Ui.Sub), 1 => new MicTest(), 2 => new KeyEditor(Refresh), 3 => new JobEditor(), _ => Try(),
        };
        var dots = Ui.Row(); dots.HorizontalAlignment = HorizontalAlignment.Center; dots.Height = 54;
        if (Step > 0) for (var i = 1; i <= Last; i++) dots.Children.Add(new Border { Width = i == Step ? 22 : 8, Height = 5, CornerRadius = new CornerRadius(3), Background = i <= Step ? Ui.Ink : Ui.Line, VerticalAlignment = VerticalAlignment.Center }.At(3, 0, 3));
        _next = Ui.Primary(Step == 0 ? "开始设置" : Step == Last ? "开始使用" : "继续", () => { if (Step == Last) _done(); else Step++; });
        var bottom = Ui.Bar(Step == 0 ? new Border() : Ui.Plain("上一步", () => Step--, Ui.Sub), Step is 2 or 3 ? Ui.Plain("跳过", () => Step++, Ui.Sub).At(0, 0, 10) : null, _next);
        if (bottom.Children[^1] is Button b) b.HorizontalAlignment = HorizontalAlignment.Left;
        var head = Ui.Text(title, 30, bold: true); head.LineHeight = 40;
        var main = Ui.Col(Step == 0 ? new Border { Child = Ui.LogoView(74), HorizontalAlignment = HorizontalAlignment.Left }.At(0, 40, 0, 26) : null, head, Ui.Text(text, 14.5, Ui.Sub).At(0, 11, 0, 24), mid); main.Width = 500;
        var g = new Grid(); g.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto }); g.RowDefinitions.Add(new RowDefinition()); g.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        var sv = new ScrollViewer { Content = main, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Focusable = false }; bottom.Width = 500; bottom.Margin = new Thickness(0, 20, 0, 28);
        Grid.SetRow(sv, 1); Grid.SetRow(bottom, 2); g.Children.Add(dots); g.Children.Add(sv); g.Children.Add(bottom);
        _body.Content = g; Refresh();
    }

    private UIElement Try()
    {
        var t = new TextBox { MinHeight = 110, TextWrapping = TextWrapping.Wrap, AcceptsReturn = true, FontSize = 16, Padding = new Thickness(13), BorderBrush = Ui.Line };
        t.Loaded += (_, _) => t.Focus();
        return Ui.Col(Ui.Text("「那个，我们明天下午三点，哦不对，四点开会，嗯，记得带上合同。」", 15.5).At(0, 0, 0, 14), t, _engine = Ui.Text(LocalAsr.Status, 13, Ui.Sub).At(0, 10));
    }

    private sealed class MicTest : UserControl
    {
        private readonly Recorder _r = new();
        public MicTest()
        {
            var bar = new Border { Background = Ui.Ink, CornerRadius = new CornerRadius(5), Height = 10, Width = 4, HorizontalAlignment = HorizontalAlignment.Left };
            var msg = Ui.Text("", 13, Ui.Warn).At(0, 12);
            var devs = Recorder.Devices().Select(d => (d.id.ToString(), d.name)).Prepend(("-1", "跟随系统"));
            Content = Ui.Col(Ui.Bar(Ui.Text("麦克风"), Ui.Pick(devs, Store.Settings.Microphone.ToString(), v => { Store.Settings.Microphone = int.Parse(v); Store.SaveSettings(); Run(); })).At(0, 0, 0, 16), new Border { Child = bar, Background = Ui.Fill, CornerRadius = new CornerRadius(5), Height = 10 }, msg);
            _r.Level += v => Dispatcher.BeginInvoke(() => bar.Width = 4 + Math.Min(1, v * 9) * 490);
            Loaded += (_, _) => Run(); Unloaded += (_, _) => _r.Stop();
            void Run() { try { _r.Start(Store.Settings.Microphone); msg.Text = ""; } catch (UserError e) { msg.Text = e.Message; } }
        }
    }
}
