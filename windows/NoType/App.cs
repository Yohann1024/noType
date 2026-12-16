using System.IO;
using System.Windows;
using System.Windows.Threading;
using NoType.Core;
using NoType.UI;
using Forms = System.Windows.Forms;

namespace NoType;

public sealed class App : Application
{
    public static bool Quitting;
    private Controller? _c;
    private MainWindow? _main;
    private Forms.NotifyIcon? _tray;

    [STAThread]
    public static int Main(string[] args)
    {
        if (args.Length > 0 && args[0] == "--test") return SelfTest.Run(args[1..]);
        using var one = new Mutex(true, @"Local\noType.app", out var first);
        using var wake = new EventWaitHandle(false, EventResetMode.AutoReset, @"Local\noType.show");
        if (!first) { wake.Set(); return 0; }              // 已经开着：把它的窗口叫出来
        var app = new App();
        new Thread(() => { while (wake.WaitOne()) app.Dispatcher.BeginInvoke(app.Open); }) { IsBackground = true }.Start();
        app.Startup += (_, _) => app.Begin(args.Contains("--background"));
        return app.Run();
    }

    private void Begin(bool quiet)
    {
        ShutdownMode = ShutdownMode.OnExplicitShutdown;
        DispatcherUnhandledException += (_, e) => { Log(e.Exception); e.Handled = true; };
        TaskScheduler.UnobservedTaskException += (_, e) => { Log(e.Exception); e.SetObserved(); };
        Store.Load();
        _c = new Controller(Dispatcher);
        _c.Keys.Install();
        var menu = new Forms.ContextMenuStrip();
        menu.Items.Add("打开 noType", null, (_, _) => Open());
        menu.Items.Add("重贴上一条", null, async (_, _) => { await Task.Delay(300); await _c.PasteLast(); });
        menu.Items.Add(new Forms.ToolStripSeparator());
        menu.Items.Add("退出", null, (_, _) => Quit());
        _tray = new Forms.NotifyIcon { Icon = new System.Drawing.Icon(typeof(App).Assembly.GetManifestResourceStream("noType.ico")!), Text = "noType", Visible = true, ContextMenuStrip = menu };
        _tray.MouseClick += (_, e) => { if (e.Button == Forms.MouseButtons.Left) Open(); };
        if (Store.Settings.OnboardingDone && Store.Settings.Engine == Engine.Local) _ = Prepare();
        if (!quiet || !Store.Settings.OnboardingDone) Open();
    }

    private static async Task Prepare() { try { await LocalAsr.Prepare(); } catch (UserError) { } }

    private void Open()
    {
        _main ??= new MainWindow(_c);
        _main.Render(); _main.Show();
        if (_main.WindowState == WindowState.Minimized) _main.WindowState = WindowState.Normal;
        _main.Activate();
    }

    private void Quit() { Quitting = true; _c?.Dispose(); if (_tray is not null) { _tray.Visible = false; _tray.Dispose(); } Shutdown(); }

    /// 只记录出错的位置，不记录说过的话
    public static void Log(Exception e)
    {
        try
        {
            var p = Path.Combine(Store.Dir, "error.log");
            if (File.Exists(p) && new FileInfo(p).Length > 500_000) File.Delete(p);
            File.AppendAllText(p, $"{DateTime.Now:s} {e.GetType().Name}: {e.Message}\n{e.StackTrace}\n\n");
        }
        catch { }
    }
}
