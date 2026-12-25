using System;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using Kage.Core;
using Kage.Platform;

namespace Kage.Shell;

public partial class CodeWorkshopView : UserControl
{
    private readonly AgentRuntime runtime;
    private readonly System.Windows.Threading.DispatcherTimer statusTimer = new() { Interval = TimeSpan.FromSeconds(1) };
    private (int Port, bool Recovering)? displayedStatus;
    public CodeWorkshopView(AgentRuntime runtime)
    {
        this.runtime = runtime;
        InitializeComponent();
        statusTimer.Tick += (_, _) => RefreshListener();
        Loaded += (_, _) => { RefreshPairing(); statusTimer.Start(); };
        Unloaded += (_, _) => statusTimer.Stop();
    }

    public void Load(AgentSettings settings)
    {
        DirectPort.Text = settings.DirectPort.ToString();
        WorkshopOrigins.Text = settings.WorkshopOrigins;
        RefreshPairing();
    }
    private void InputRowMouseUp(object sender, MouseButtonEventArgs e) => FormInput.FocusRow(sender, e);
    private void RefreshBrowsers(object sender, EventArgs e) => RefreshPairing();
    private void RefreshPairing()
    {
        var pairing = runtime.Workshop.Pairing;
        RevokePhone.IsEnabled = pairing.PhonePaired;
        var browsers = pairing.Browsers();
        Browsers.ItemsSource = browsers;
        Browsers.SelectedIndex = browsers.Length > 0 ? 0 : -1;
        RevokeBrowser.IsEnabled = browsers.Length > 0;
        PairStatus.Text = "手机" + (pairing.PhonePaired ? "已配对" : "未配对") + " · 网页 " + browsers.Length + " 个授权";
        RefreshListener(force: true);
    }

    private void RefreshListener(bool force = false)
    {
        var port = runtime.Workshop.Port;
        var recovering = runtime.Workshop.Recovering;
        if (!force && displayedStatus == (port, recovering)) return;
        displayedStatus = (port, recovering);
        ListeningStatus.Text = recovering ? "工坊监听中断，正在自动重试。"
            : port > 0
            ? "工坊端口 " + port + " · 局域网地址 " + string.Join("、", AgentLanEndpoint.Addresses())
            : "尚未启用工坊端口，请先填写并保存配置。";
    }

    private async void SaveClick(object sender, RoutedEventArgs e)
    {
        IsEnabled = false;
        try
        {
            if (!int.TryParse(DirectPort.Text, out var port) || port is < 0 or > 65535)
                throw new ArgumentException("工坊端口必须为 0–65535 的整数。");
            await runtime.UpdateConfigurationAsync(null, null, connect: false, directPort: port,
                workshopOrigins: WorkshopOrigins.Text.Trim());
            RefreshPairing();
            Message.Text = "工坊配置已保存。";
        }
        catch (Exception error) { Message.Text = error.Message; }
        finally { IsEnabled = true; }
    }

    private void PairClick(object sender, RoutedEventArgs e)
    {
        var workshop = runtime.Workshop;
        if (workshop.Port <= 0 || DirectPort.Text.Trim() != workshop.Port.ToString()
            || WorkshopOrigins.Text.Trim() != runtime.Store.Load().WorkshopOrigins)
        { Message.Text = "请先保存有效的工坊配置，再生成配对码。"; return; }
        var web = ((Button)sender).Tag is "browser";
        var target = web ? "网页" : "手机";
        var owner = Window.GetWindow(this);
        if (MessageBox.Show(owner, $"允许{target}访问工坊项目、会话和执行任务？" + (web ? "其他已配对网页不受影响。" : "配对成功后原手机将断开。"),
            "工坊授权", MessageBoxButton.YesNo, MessageBoxImage.Warning, MessageBoxResult.No) != MessageBoxResult.Yes) return;
        var code = workshop.Pairing.Begin(web);
        try
        {
            MessageBox.Show(owner, $"在{target}工坊的执行电脑连接设置填写配对码，再点测试连接。\n\n工坊端口    {workshop.Port}\n局域网地址    {string.Join("、", AgentLanEndpoint.Addresses())}\n工坊配对码    {code}\n\n3 分钟内有效，配对成功后立即失效。请保持此窗口打开，关闭也会使配对码失效。",
                "工坊配对" + target, MessageBoxButton.OK, MessageBoxImage.Information);
        }
        finally { workshop.Pairing.Cancel(web, code); RefreshPairing(); }
    }

    private void RevokeClick(object sender, RoutedEventArgs e)
    {
        var web = ((Button)sender).Tag is "browser";
        var item = Browsers.SelectedItem as WorkshopPairing.Browser;
        if (web && item == null) return;
        if (MessageBox.Show(Window.GetWindow(this), (web ? item + "\n" : "") + "撤销后将断开对应工坊连接，需要重新配对。已运行的任务会继续执行。",
            web ? "撤销工坊网页" : "撤销工坊手机", MessageBoxButton.YesNo, MessageBoxImage.Warning, MessageBoxResult.No) != MessageBoxResult.Yes) return;
        try
        {
            if (web) runtime.Workshop.Pairing.RevokeBrowser(item!.Id);
            else runtime.Workshop.Pairing.RevokePhone();
            RefreshPairing();
        }
        catch (Exception) { Message.Text = "无法撤销工坊配对，请检查本机配置目录权限。"; }
    }
}
