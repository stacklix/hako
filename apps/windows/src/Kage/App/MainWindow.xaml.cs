using System;
using System.ComponentModel;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using Kage.Core;
using Kage.Features.SystemMonitor;
using Kage.Platform;
using Forms = System.Windows.Forms;

namespace Kage.Shell;

public partial class MainWindow : Window
{
    private readonly AgentRuntime runtime;
    private readonly MonitorView monitor;
    private readonly ServerSettingsView settings;
    private readonly CodeWorkshopView workshop;
    private AndroidManagementView? android;
    private readonly Forms.NotifyIcon tray;
    private readonly System.Drawing.Icon trayIcon;
    private bool exiting;

    public MainWindow(AgentRuntime runtime, Func<Task> exit)
    {
        this.runtime = runtime;
        InitializeComponent();
        UpdateVersionNotice();
        monitor = new MonitorView(runtime.Metrics, runtime.Connection);
        settings = new ServerSettingsView(ApplyAsync, ClearAsync, SaveKeyAsync, AgentStartup.ForCurrentProcess(runtime.Store.DirectoryPath),
            devicePort => runtime.UpdateConfigurationAsync(null, null, connect: false, devicePort: devicePort));
        workshop = new CodeWorkshopView(runtime);
        settings.Runtime = runtime;
        runtime.StatusChanged += StatusChanged;
        runtime.MetricsReceived += MetricsReceived;
        runtime.SettingsChanged += SettingsChanged;
        var menu = new Forms.ContextMenuStrip();
        menu.Items.Add("打开 Kage", null, (_, _) => Dispatcher.Invoke(ShowWindow));
        menu.Items.Add("退出", null, async (_, _) => await Dispatcher.InvokeAsync(exit).Task.Unwrap());
        using (var stream = Application.GetResourceStream(new Uri("pack://application:,,,/Assets/Kage.ico")).Stream)
        using (var icon = new System.Drawing.Icon(stream, Forms.SystemInformation.SmallIconSize))
            trayIcon = (System.Drawing.Icon)icon.Clone();
        tray = new Forms.NotifyIcon { Icon = trayIcon, Text = "Kage · 设备代理", ContextMenuStrip = menu, Visible = true };
        tray.DoubleClick += (_, _) => Dispatcher.Invoke(ShowWindow);
        Closing += OnClosing;
        Loaded += (_, _) =>
        {
            Home();
            try
            {
                var saved = runtime.Store.Load();
                settings.Load(saved);
                workshop.Load(saved);
                ConnectionStatus.Text = runtime.Connection.Status.Message;
                UpdateVersionNotice();
            }
            catch (Exception e) { ConnectionStatus.Text = "配置读取失败：" + e.Message; Page.Content = settings; }
        };
    }

    private Task ApplyAsync(string url, string account, int devicePort) => runtime.UpdateConfigurationAsync(url, account, connect: true, devicePort: devicePort);
    private async Task SaveKeyAsync(string privateKey)
    {
        await runtime.UpdatePrivateKeyAsync(privateKey, reloadForm: false);
        ConnectionStatus.Text = "设备密钥已保存，请登记服务端公钥后重新连接。";
    }
    private Task ClearAsync() => runtime.ClearAsync();
    private void StatusChanged(string text) => Dispatcher.InvokeAsync(() =>
    {
        ConnectionStatus.Text = text;
        UpdateVersionNotice();
    });
    private void UpdateVersionNotice()
    {
        var warning = runtime.Connection.CompatibilityWarning;
        VersionNotice.Visibility = warning is null ? Visibility.Collapsed : Visibility.Visible;
        VersionNoticeText.Text = warning is null ? "" : warning + "\n\n仅版本提示，不影响继续连接和使用。";
    }
    private void MetricsReceived(Metrics result) => Dispatcher.InvokeAsync(() => monitor.Display(result));
    private void SettingsChanged(AgentSettings value, bool reloadForm) { if (reloadForm) Dispatcher.InvokeAsync(() => { settings.Load(value); workshop.Load(value); }); }
    public void ShowWindow() { Show(); WindowState = WindowState.Normal; Activate(); }
    private void OnClosing(object? sender, CancelEventArgs e) { if (!exiting) { e.Cancel = true; Hide(); } }
    public void DisposeForExit()
    {
        exiting = true; runtime.StatusChanged -= StatusChanged; runtime.MetricsReceived -= MetricsReceived; runtime.SettingsChanged -= SettingsChanged;
        monitor.Dispose(); tray.Dispose(); trayIcon.Dispose();
    }
    private void HomeClick(object sender, RoutedEventArgs e) => Home();
    private void MonitorClick(object sender, RoutedEventArgs e) => Page.Content = monitor;
    private void AndroidClick(object sender, RoutedEventArgs e)
    {
        try { Page.Content = android ??= new AndroidManagementView(runtime.Android); }
        catch (Exception) { ConnectionStatus.Text = "Android 管理数据读取失败，请检查当前用户的 Kage 数据目录。"; }
    }
    private void SettingsClick(object sender, RoutedEventArgs e) => Page.Content = settings;
    private void WorkshopClick(object sender, RoutedEventArgs e) => Page.Content = workshop;
    private void Home()
    {
        var panel = new StackPanel();
        panel.Children.Add(new TextBlock { Text = "你的日常，收进一个盒子。", FontSize = 26, FontWeight = FontWeights.Bold, Margin = new Thickness(0, 20, 0, 12) });
        panel.Children.Add(new TextBlock { Text = "HAKO · 个人工具箱", Foreground = System.Windows.Media.Brushes.SlateGray, Margin = new Thickness(0, 0, 0, 30) });
        var button = new Button { Content = "设备监控\nCPU · 内存 · 远程查询", HorizontalContentAlignment = HorizontalAlignment.Left, Padding = new Thickness(24), FontSize = 18 };
        button.Click += MonitorClick; panel.Children.Add(button);
        panel.Children.Add(new TextBlock { Text = "关闭窗口后继续在系统托盘运行。通过托盘菜单退出应用。", TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 24, 0, 0) });
        Page.Content = panel;
    }
}
