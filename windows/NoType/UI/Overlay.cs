using System.Windows;
using System.Windows.Controls;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Shapes;
using System.Windows.Threading;
using NoType.Core;

namespace NoType.UI;

/// <summary>屏幕底部的黑色悬浮条，不抢焦点</summary>
public sealed class Overlay
{
    private readonly Window _w;
    private readonly Border _pill;
    private readonly Rectangle[] _bars = new Rectangle[14];
    private readonly double[] _lv = Enumerable.Repeat(0.08, 14).ToArray();
    private readonly DispatcherTimer _hide = new();
    public event Action? CancelClicked, FinishClicked;
    public bool Showing => _w.IsVisible;

    public Overlay()
    {
        _pill = new Border { Background = Ui.B(0x121214), BorderBrush = Ui.B(0xFFFFFF, 0.14), BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(23), Padding = new Thickness(14, 0, 14, 0), MinHeight = 46, MinWidth = 110, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Bottom };
        _w = new Window
        {
            WindowStyle = WindowStyle.None, AllowsTransparency = true, Background = Brushes.Transparent, ShowInTaskbar = false, Topmost = true, ShowActivated = false, Focusable = false, ResizeMode = ResizeMode.NoResize,
            Width = 620, Height = 120, Content = _pill, FontFamily = Ui.Font, Title = "noType",
        };
        _w.SourceInitialized += (_, _) => Native.NoActivate(new WindowInteropHelper(_w).Handle);
        _hide.Tick += (_, _) => Hide();
    }

    private void Show(UIElement c, double seconds = 0)
    {
        _hide.Stop();
        _pill.Child = c;
        if (!_w.IsVisible)
        {
            var a = SystemParameters.WorkArea;
            _w.Left = a.Left + (a.Width - _w.Width) / 2; _w.Top = a.Bottom - _w.Height - 26;
            _w.Show();
            if (Ui.Motion) { _pill.Opacity = 0; Ui.Fade(_pill, 1, 120); }
        }
        if (seconds > 0) { _hide.Interval = TimeSpan.FromSeconds(seconds); _hide.Start(); }
    }

    public void Hide() { _hide.Stop(); if (_w.IsVisible) _w.Hide(); }

    private static Button Round(string icon, string tip, Brush bg, Action a) { var b = Ui.IconButton(icon, tip, a, 14); b.Width = b.Height = 28; b.Background = bg; ((TextBlock)b.Content).Foreground = Brushes.White; ((TextBlock)b.Content).FontSize = 11; b.Padding = new Thickness(8); return b; }

    public void Recording(Mode m, bool free)
    {
        var bars = new StackPanel { Orientation = Orientation.Horizontal, Height = 28, VerticalAlignment = VerticalAlignment.Center };
        for (var i = 0; i < _bars.Length; i++) bars.Children.Add(_bars[i] = new Rectangle { Width = 3, Height = 4, RadiusX = 1.5, RadiusY = 1.5, Fill = Brushes.White, Margin = new Thickness(1.5, 0, 1.5, 0), VerticalAlignment = VerticalAlignment.Center });
        Array.Fill(_lv, 0.08); Draw();
        Show(Ui.Row(
            free ? Round("", "取消", Ui.B(0xFFFFFF, 0.2), () => CancelClicked?.Invoke()).At(0, 0, 10) : null,
            m == Mode.Dictate ? null : Ui.Text(m == Mode.Ask ? "随便问" : "翻译成" + Store.Settings.TranslateTarget, 12.5, Ui.B(0xFFFFFF, 0.85), true).At(2, 0, 10),
            bars,
            free ? Round("", "完成", Ui.B(0x3B82F6), () => FinishClicked?.Invoke()).At(10) : null));
    }

    public void Level(float rms)
    {
        var v = Math.Clamp(rms < 0.03 ? rms * 18 : rms * 9, 0.08, 1);
        Array.Copy(_lv, 1, _lv, 0, _lv.Length - 1); _lv[^1] = v;
        Draw();
    }
    private void Draw() { for (var i = 0; i < _bars.Length; i++) if (_bars[i] is { } b) b.Height = 4 + _lv[i] * 22; }

    public void Thinking(Mode m)
    {
        var dots = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        for (var i = 0; i < 3; i++)
        {
            var d = new Ellipse { Width = 6, Height = 6, Fill = Brushes.White, Margin = new Thickness(2.5, 0, 2.5, 0), Opacity = 0.35 };
            d.BeginAnimation(UIElement.OpacityProperty, new DoubleAnimation(0.3, 1, TimeSpan.FromMilliseconds(420)) { AutoReverse = true, RepeatBehavior = RepeatBehavior.Forever, BeginTime = TimeSpan.FromMilliseconds(i * 140) });
            dots.Children.Add(d);
        }
        Show(Ui.Row(dots, Ui.Text(m == Mode.Ask ? "思考中" : m == Mode.Translate ? "翻译中" : "整理中", 13, Ui.B(0xFFFFFF, 0.9)).At(9, 0, 2)));
    }

    public void Message(string t, bool warn, double seconds)
    {
        var x = Ui.Text(t, 13, Brushes.White).At(9, 12, 2, 12); x.MaxWidth = 460;
        Show(Ui.Row(Ui.Icon(warn ? "" : "", 14, warn ? Ui.B(0xFBBF24) : Ui.B(0x86EFAC)), x), seconds);
    }

    /// 「学会了」：错词划掉 → 换成对的 → 光点散开 → 词数加一
    public async void Learned(LearnedNotice n)
    {
        var motion = Ui.Motion;
        var star = Ui.Icon("", 17, Ui.Accent);
        var burst = new Canvas { Width = 28, Height = 28 };
        var dots = Enumerable.Range(0, 8).Select(i => { var d = new Ellipse { Width = i % 2 == 0 ? 4 : 2.6, Height = i % 2 == 0 ? 4 : 2.6, Fill = Ui.Accent, Opacity = 0, RenderTransform = new TranslateTransform(13, 13) }; burst.Children.Add(d); return d; }).ToArray();
        var left = new Grid { Width = 28, Height = 28 }; left.Children.Add(burst); left.Children.Add(star);
        var word = Ui.Text(motion && n.Wrong.Length > 0 ? n.Wrong : n.Word, 15, Brushes.White, true, false);
        var count = Ui.Text(Math.Max(0, n.Total - n.More - 1).ToString(), 16, Ui.Accent, true); count.HorizontalAlignment = HorizontalAlignment.Center;
        var undo = Ui.IconButton("", "不用记", () =>
        {
            Store.Dictionary.RemoveAll(w => w.Auto && w.Word == n.Word && DateTime.Now - w.Created < TimeSpan.FromMinutes(2));
            Store.SaveDictionary(); Message("好，不记这个词", false, 1.4);
        });
        undo.Content = Ui.Text("不用记", 12, Ui.B(0xFFFFFF, 0.75)); undo.Background = Ui.B(0xFFFFFF, 0.14); undo.Padding = new Thickness(11, 6, 11, 6);
        Show(Ui.Row(left, Ui.Col(Ui.Text("学会了", 11, Ui.B(0xFFFFFF, 0.6)), word).At(11, 7, 0, 7), Ui.Col(count, Ui.Text("个词", 10, Ui.B(0xFFFFFF, 0.55))).At(18, 0, 14), undo), 4.4);
        var mine = _pill.Child;
        if (motion && n.Wrong.Length > 0)
        {
            await Task.Delay(350); if (_pill.Child != mine) return;
            word.TextDecorations = TextDecorations.Strikethrough; word.Foreground = Ui.B(0xFFFFFF, 0.55);
            await Task.Delay(500); if (_pill.Child != mine) return;
            word.TextDecorations = null; word.Foreground = Brushes.White;
            word.Text = n.Word;
            var tr = new TranslateTransform(); word.RenderTransform = tr;
            tr.BeginAnimation(TranslateTransform.YProperty, new DoubleAnimation(14, 0, TimeSpan.FromMilliseconds(380)) { EasingFunction = new BackEase { Amplitude = 0.6 } });
            for (var i = 0; i < 8; i++)
            {
                var a = i / 8.0 * 2 * Math.PI; var t = (TranslateTransform)dots[i].RenderTransform; var e = new CubicEase();
                t.BeginAnimation(TranslateTransform.XProperty, new DoubleAnimation(13, 13 + Math.Cos(a) * 22, TimeSpan.FromMilliseconds(700)) { EasingFunction = e });
                t.BeginAnimation(TranslateTransform.YProperty, new DoubleAnimation(13, 13 + Math.Sin(a) * 22, TimeSpan.FromMilliseconds(700)) { EasingFunction = e });
                dots[i].BeginAnimation(UIElement.OpacityProperty, new DoubleAnimation(1, 0, TimeSpan.FromMilliseconds(700)));
            }
            await Task.Delay(200);
        }
        if (n.More > 0) word.Text = $"{n.Word} 等 {n.More + 1} 个词";
        count.Text = n.Total.ToString();
    }
}

/// <summary>随便问的回答</summary>
public sealed class AnswerWindow : Window
{
    public AnswerWindow(string question, string answer, nint target)
    {
        Resources.MergedDictionaries.Add(Ui.Styles);
        Title = "随便问"; Width = 470; SizeToContent = SizeToContent.Height; MaxHeight = 560; WindowStyle = WindowStyle.None; AllowsTransparency = true; Background = Brushes.Transparent; Topmost = true; ShowInTaskbar = false; ShowActivated = false; FontFamily = Ui.Font; ResizeMode = ResizeMode.NoResize;
        var text = new TextBox { Text = answer, IsReadOnly = true, TextWrapping = TextWrapping.Wrap, BorderThickness = default, Background = Brushes.Transparent, FontSize = 14.5, Foreground = Ui.Ink, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, MaxHeight = 380 };
        TextBlock.SetLineHeight(text, 23);
        Button? copy = null;
        copy = Ui.Soft("复制", async () => { if (await TextIO.Copy(answer)) ((TextBlock)copy!.Content).Text = "已复制"; });
        var card = Ui.Box(Ui.Col(Ui.Bar(Ui.Text(question, 12.5, Ui.Sub, wrap: false), Ui.IconButton("", "关闭", Close)), text.At(0, 10, 0, 16),
            Ui.Row(copy, Ui.Soft("插入到光标处", async () => { Close(); await TextIO.Insert(answer, target); }).At(8))), 18);
        card.Margin = new Thickness(14);
        card.Effect = new System.Windows.Media.Effects.DropShadowEffect { BlurRadius = 22, ShadowDepth = 3, Opacity = 0.2 };
        card.MouseLeftButtonDown += (_, e) => { if (e.OriginalSource is Border or StackPanel or DockPanel) DragMove(); };
        Content = card;
        Loaded += (_, _) => { var a = SystemParameters.WorkArea; Left = a.Left + (a.Width - ActualWidth) / 2; Top = a.Bottom - ActualHeight - 60; };
        KeyDown += (_, e) => { if (e.Key == System.Windows.Input.Key.Escape) Close(); };
    }
}
