using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Data;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Media.Imaging;
using System.Windows.Shapes;

namespace NoType.UI;

/// <summary>颜色和小组件，和 Mac、iOS 版同一套样子</summary>
internal static class Ui
{
    public static Brush B(uint rgb, double a = 1) { var b = new SolidColorBrush(Color.FromRgb((byte)(rgb >> 16), (byte)(rgb >> 8), (byte)rgb)) { Opacity = a }; b.Freeze(); return b; }
    public static readonly Brush Page = B(0xFDFDFD), Card = B(0xFFFFFF), Line = B(0xECECEE), Fill = B(0xF3F3F4), Ink = B(0x1C191A), Sub = B(0x6E6E73), Faint = B(0xA3A3A8), Link = B(0x2B62D9), Warn = B(0xC2410C), Side = B(0xF8F8F9);
    public static readonly Brush Accent = new LinearGradientBrush(Color.FromRgb(140, 204, 255), Color.FromRgb(184, 168, 255), 45);
    public static readonly FontFamily Font = new("Segoe UI Variable Text, Segoe UI, Microsoft YaHei UI");
    public static readonly FontFamily Icons = new("Segoe Fluent Icons, Segoe MDL2 Assets");

    public static TextBlock Text(string s, double size = 14, Brush? c = null, bool bold = false, bool wrap = true) => new()
    { Text = s, FontSize = size, Foreground = c ?? Ink, FontWeight = bold ? FontWeights.SemiBold : FontWeights.Normal, TextWrapping = wrap ? TextWrapping.Wrap : TextWrapping.NoWrap, TextTrimming = wrap ? TextTrimming.None : TextTrimming.CharacterEllipsis, VerticalAlignment = VerticalAlignment.Center };
    public static TextBlock Icon(string g, double size = 16, Brush? c = null) => new() { Text = g, FontFamily = Icons, FontSize = size, Foreground = c ?? Ink, VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Center };

    public static T At<T>(this T e, double l = 0, double t = 0, double r = 0, double b = 0) where T : FrameworkElement { e.Margin = new Thickness(l, t, r, b); return e; }
    public static StackPanel Col(params UIElement?[] c) { var p = new StackPanel(); foreach (var x in c) if (x is not null) p.Children.Add(x); return p; }
    public static StackPanel Row(params UIElement?[] c) { var p = Col(c); p.Orientation = Orientation.Horizontal; return p; }
    /// 左边占满，右边靠右
    public static DockPanel Bar(UIElement left, params UIElement?[] right)
    {
        var d = new DockPanel();
        foreach (var r in right.Reverse()) if (r is not null) { DockPanel.SetDock(r, Dock.Right); d.Children.Add(r); }
        d.Children.Add(left);
        return d;
    }
    public static Border Box(UIElement c, double pad = 16) => new() { Child = c, Background = Card, BorderBrush = Line, BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(14), Padding = new Thickness(pad) };
    public static Border Group(params UIElement?[] rows)
    {
        var p = new StackPanel(); var first = true;
        foreach (var r in rows)
        {
            if (r is null) continue;
            if (!first) p.Children.Add(new Border { Height = 1, Background = Line });
            first = false;
            p.Children.Add(new Border { Child = r, Padding = new Thickness(16, 12, 16, 12) });
        }
        return Box(p, 0);
    }
    public static TextBlock Head(string s) => Text(s, 13, Sub).At(4, 22, 0, 8);

    private static ControlTemplate Round(double radius)
    {
        var t = new ControlTemplate(typeof(Button));
        var b = new FrameworkElementFactory(typeof(Border), "b");
        b.SetValue(Border.CornerRadiusProperty, new CornerRadius(radius));
        b.SetBinding(Border.BackgroundProperty, new Binding("Background") { RelativeSource = RelativeSource.TemplatedParent });
        b.SetBinding(Border.PaddingProperty, new Binding("Padding") { RelativeSource = RelativeSource.TemplatedParent });
        var c = new FrameworkElementFactory(typeof(ContentPresenter));
        c.SetValue(FrameworkElement.HorizontalAlignmentProperty, new TemplateBindingExtension(Control.HorizontalContentAlignmentProperty));
        c.SetValue(FrameworkElement.VerticalAlignmentProperty, VerticalAlignment.Center);
        b.AppendChild(c); t.VisualTree = b;
        t.Triggers.Add(new Trigger { Property = UIElement.IsMouseOverProperty, Value = true, Setters = { new Setter(UIElement.OpacityProperty, 0.86, "b") } });
        t.Triggers.Add(new Trigger { Property = ButtonBase.IsPressedProperty, Value = true, Setters = { new Setter(UIElement.OpacityProperty, 0.65, "b") } });
        t.Triggers.Add(new Trigger { Property = UIElement.IsEnabledProperty, Value = false, Setters = { new Setter(UIElement.OpacityProperty, 0.35, "b") } });
        t.Triggers.Add(new Trigger { Property = UIElement.IsKeyboardFocusedProperty, Value = true, Setters = { new Setter(Border.BorderBrushProperty, Link, "b"), new Setter(Border.BorderThicknessProperty, new Thickness(2), "b") } });
        return t;
    }
    private static Button Make(object c, Brush bg, Thickness pad, double radius, Action a, string? tip = null)
    {
        var b = new Button { Content = c, Background = bg, Padding = pad, BorderThickness = default, Template = Round(radius), Cursor = Cursors.Hand, FontSize = 14, HorizontalContentAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center, FocusVisualStyle = null };
        if (tip is not null) { b.ToolTip = tip; System.Windows.Automation.AutomationProperties.SetName(b, tip); }
        b.Click += (_, _) => a();
        return b;
    }
    public static Button Primary(string t, Action a) => Make(Text(t, 14, Brushes.White, true), Ink, new Thickness(24, 10, 24, 10), 21, a);
    public static Button Soft(string t, Action a) => Make(Text(t, 13), Fill, new Thickness(14, 7, 14, 7), 16, a);
    public static Button Plain(string t, Action a, Brush? c = null) => Make(Text(t, 13, c ?? Link), Brushes.Transparent, new Thickness(6, 5, 6, 5), 6, a);
    public static Button IconButton(string g, string tip, Action a, double radius = 8) => Make(Icon(g, 14, Sub), Brushes.Transparent, new Thickness(8), radius, a, tip);
    public static Button Chip(string t, bool on, Action a) => Make(Text(t, 13, on ? Brushes.White : Ink, on), on ? Ink : Fill, new Thickness(13, 6, 13, 6), 15, a).At(0, 0, 7, 7);
    public static Button Nav(string icon, string t, bool on, Action a)
    {
        var b = Make(Row(Icon(icon, 15, on ? Ink : Sub).At(0, 0, 11), Text(t, 14, on ? Ink : Sub, on)), on ? B(0xE9E9EB) : Brushes.Transparent, new Thickness(12, 9, 12, 9), 9, a);
        b.HorizontalContentAlignment = HorizontalAlignment.Left;
        return b;
    }

    public static FrameworkElement Field(string hint, string value, Action<string> changed, bool secret = false, Action? enter = null)
    {
        var ph = Text(hint, 14, Faint, wrap: false).At(15, 0, 12); ph.IsHitTestVisible = false;
        Control c;
        if (secret)
        {
            var p = new PasswordBox { Password = value }; p.PasswordChanged += (_, _) => { ph.Visibility = p.Password.Length == 0 ? Visibility.Visible : Visibility.Hidden; changed(p.Password.Trim()); }; c = p;
        }
        else
        {
            var t = new TextBox { Text = value }; t.TextChanged += (_, _) => { ph.Visibility = t.Text.Length == 0 ? Visibility.Visible : Visibility.Hidden; changed(t.Text); }; c = t;
        }
        ph.Visibility = value.Length == 0 ? Visibility.Visible : Visibility.Hidden;
        c.BorderThickness = default; c.Background = Brushes.Transparent; c.FontSize = 14; c.Padding = new Thickness(12, 10, 12, 10); c.VerticalContentAlignment = VerticalAlignment.Center; c.Foreground = Ink;
        System.Windows.Automation.AutomationProperties.SetName(c, hint);
        if (enter is not null) c.KeyDown += (_, e) => { if (e.Key == Key.Enter) enter(); };
        var g = new Grid(); g.Children.Add(c); g.Children.Add(ph);
        var box = new Border { Child = g, Background = Card, BorderBrush = Line, BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(11) };
        c.GotKeyboardFocus += (_, _) => box.BorderBrush = Ink; c.LostKeyboardFocus += (_, _) => box.BorderBrush = Line;
        box.Tag = c;
        return box;
    }

    public static CheckBox Switch(bool on, Action<bool> set, string name)
    {
        var t = new ControlTemplate(typeof(CheckBox));
        var g = new FrameworkElementFactory(typeof(Grid)); g.SetValue(FrameworkElement.WidthProperty, 42.0); g.SetValue(FrameworkElement.HeightProperty, 24.0); g.SetValue(Panel.BackgroundProperty, Brushes.Transparent);
        var b = new FrameworkElementFactory(typeof(Border), "bg"); b.SetValue(Border.CornerRadiusProperty, new CornerRadius(12)); b.SetValue(Border.BackgroundProperty, B(0xD5D5D8));
        var k = new FrameworkElementFactory(typeof(Ellipse), "k"); k.SetValue(FrameworkElement.WidthProperty, 18.0); k.SetValue(FrameworkElement.HeightProperty, 18.0); k.SetValue(Shape.FillProperty, Brushes.White); k.SetValue(FrameworkElement.HorizontalAlignmentProperty, HorizontalAlignment.Left); k.SetValue(FrameworkElement.MarginProperty, new Thickness(3, 0, 3, 0));
        g.AppendChild(b); g.AppendChild(k); t.VisualTree = g;
        t.Triggers.Add(new Trigger { Property = ToggleButton.IsCheckedProperty, Value = true, Setters = { new Setter(Border.BackgroundProperty, Ink, "bg"), new Setter(FrameworkElement.HorizontalAlignmentProperty, HorizontalAlignment.Right, "k") } });
        t.Triggers.Add(new Trigger { Property = UIElement.IsKeyboardFocusedProperty, Value = true, Setters = { new Setter(Border.BorderBrushProperty, Link, "bg"), new Setter(Border.BorderThicknessProperty, new Thickness(2), "bg") } });
        var c = new CheckBox { IsChecked = on, Template = t, Cursor = Cursors.Hand, VerticalAlignment = VerticalAlignment.Center, FocusVisualStyle = null };
        System.Windows.Automation.AutomationProperties.SetName(c, name);
        c.Checked += (_, _) => set(true); c.Unchecked += (_, _) => set(false);
        return c;
    }
    public static DockPanel Toggle(string t, string? sub, bool on, Action<bool> set) => Bar(sub is null ? Text(t) : Col(Text(t), Text(sub, 12, Sub).At(0, 3)), Switch(on, set, t).At(16));

    public static ComboBox Pick(IEnumerable<(string id, string name)> o, string cur, Action<string> set)
    {
        var l = o.ToList(); var c = new ComboBox { MinWidth = 170, FontSize = 13, VerticalAlignment = VerticalAlignment.Center, Style = (Style)Styles["combo"] };
        foreach (var (_, n) in l) c.Items.Add(n);
        c.SelectedIndex = Math.Max(0, l.FindIndex(x => x.id == cur));
        c.SelectionChanged += (_, _) => { if (c.SelectedIndex >= 0) set(l[c.SelectedIndex].id); };
        return c;
    }

    /// 下拉框和滚动条换掉系统自带的老样式
    public static readonly ResourceDictionary Styles = (ResourceDictionary)System.Windows.Markup.XamlReader.Parse("""
        <ResourceDictionary xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml">
          <Style x:Key="combo" TargetType="ComboBox">
            <Setter Property="Foreground" Value="#1C191A"/><Setter Property="Cursor" Value="Hand"/><Setter Property="MaxDropDownHeight" Value="320"/>
            <Setter Property="ItemContainerStyle"><Setter.Value>
              <Style TargetType="ComboBoxItem"><Setter Property="Template"><Setter.Value>
                <ControlTemplate TargetType="ComboBoxItem"><Border x:Name="b" CornerRadius="8" Padding="11,8" Margin="5,1" Background="Transparent"><ContentPresenter/></Border>
                  <ControlTemplate.Triggers><Trigger Property="IsHighlighted" Value="True"><Setter TargetName="b" Property="Background" Value="#F0F0F2"/></Trigger><Trigger Property="IsSelected" Value="True"><Setter Property="FontWeight" Value="SemiBold"/></Trigger></ControlTemplate.Triggers>
                </ControlTemplate></Setter.Value></Setter></Style></Setter.Value></Setter>
            <Setter Property="Template"><Setter.Value>
              <ControlTemplate TargetType="ComboBox"><Grid>
                <ToggleButton Focusable="False" ClickMode="Press" IsChecked="{Binding IsDropDownOpen, Mode=TwoWay, RelativeSource={RelativeSource TemplatedParent}}">
                  <ToggleButton.Template><ControlTemplate TargetType="ToggleButton"><Border x:Name="f" Background="#F3F3F4" CornerRadius="10" BorderThickness="1" BorderBrush="Transparent"/>
                    <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="f" Property="Background" Value="#EAEAEC"/></Trigger></ControlTemplate.Triggers></ControlTemplate></ToggleButton.Template></ToggleButton>
                <Border x:Name="ring" CornerRadius="10" BorderThickness="2" BorderBrush="Transparent" IsHitTestVisible="False"/>
                <DockPanel IsHitTestVisible="False" Margin="13,8,11,8"><TextBlock DockPanel.Dock="Right" Text="&#xE70D;" FontFamily="Segoe Fluent Icons, Segoe MDL2 Assets" FontSize="10" Foreground="#6E6E73" VerticalAlignment="Center" Margin="9,0,0,0"/><ContentPresenter Content="{TemplateBinding SelectionBoxItem}" VerticalAlignment="Center"/></DockPanel>
                <Popup x:Name="PART_Popup" IsOpen="{TemplateBinding IsDropDownOpen}" AllowsTransparency="True" Placement="Bottom" PopupAnimation="Fade" Focusable="False">
                  <Border Background="White" CornerRadius="12" BorderBrush="#E4E4E7" BorderThickness="1" Margin="8,5,8,12" Padding="0,5" MinWidth="{TemplateBinding ActualWidth}" MaxHeight="{TemplateBinding MaxDropDownHeight}"><Border.Effect><DropShadowEffect BlurRadius="14" ShadowDepth="2" Opacity="0.16"/></Border.Effect>
                    <ScrollViewer><ItemsPresenter/></ScrollViewer></Border></Popup>
              </Grid><ControlTemplate.Triggers><Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="ring" Property="BorderBrush" Value="#2B62D9"/></Trigger></ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
          </Style>
          <Style TargetType="ScrollBar">
            <Setter Property="Width" Value="12"/><Setter Property="Background" Value="Transparent"/>
            <Setter Property="Template"><Setter.Value>
              <ControlTemplate TargetType="ScrollBar"><Grid Background="Transparent"><Track x:Name="PART_Track" IsDirectionReversed="True">
                <Track.DecreaseRepeatButton><RepeatButton Command="ScrollBar.PageUpCommand" Opacity="0" Focusable="False"/></Track.DecreaseRepeatButton>
                <Track.IncreaseRepeatButton><RepeatButton Command="ScrollBar.PageDownCommand" Opacity="0" Focusable="False"/></Track.IncreaseRepeatButton>
                <Track.Thumb><Thumb><Thumb.Template><ControlTemplate TargetType="Thumb"><Border x:Name="t" Background="#CFCFD3" CornerRadius="3" Margin="3,2"/>
                  <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="t" Property="Background" Value="#A9A9AE"/></Trigger></ControlTemplate.Triggers></ControlTemplate></Thumb.Template></Thumb></Track.Thumb>
              </Track></Grid></ControlTemplate></Setter.Value></Setter>
          </Style>
        </ResourceDictionary>
        """);

    public static BitmapImage Logo()
    {
        var b = new BitmapImage(); b.BeginInit(); b.StreamSource = typeof(Ui).Assembly.GetManifestResourceStream("logo.png"); b.CacheOption = BitmapCacheOption.OnLoad; b.EndInit(); b.Freeze();
        return b;
    }
    public static Image LogoView(double size) { var i = new Image { Source = Logo(), Width = size, Height = size }; RenderOptions.SetBitmapScalingMode(i, BitmapScalingMode.HighQuality); return i; }

    public static void Fade(UIElement e, double to, int ms = 160) => e.BeginAnimation(UIElement.OpacityProperty, new DoubleAnimation(to, TimeSpan.FromMilliseconds(ms)));
    public static bool Motion => SystemParameters.ClientAreaAnimation;
}
