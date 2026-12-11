using System;
using System.ComponentModel;
using System.Diagnostics;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using Kage.Core;

namespace Kage.Shell;

public partial class InstallationWindow : Window
{
    private readonly AgentInstallSession session;
    private bool running;
    internal InstallationWindow(AgentInstallSession session)
    {
        InitializeComponent(); this.session = session;
        VersionText.Text = "版本 " + ServerCompatibility.AgentVersion;
        Closing += OnClosing;
    }
    internal async Task RunAsync()
    {
        running = true; Retry.Visibility = Visibility.Collapsed; CloseButton.IsEnabled = false;
        await AgentInstallClient.RunAsync(session, Update, CancellationToken.None);
        running = false;
        var state = AgentGuardianControl.Read<AgentInstallSessionState>(AgentInstallClient.StatePath(session));
        if (state?.State == "complete") { await Task.Delay(500); Close(); }
    }
    private void Update(AgentInstallSessionState state)
    {
        Heading.Text = state.State switch {
            "waiting_server" => "等待服务端就绪", "failed" => "更新未完成", "complete" => "更新完成",
            "stopping" or "installing" => "正在安装新版", "starting" or "verifying" => "正在启动新版", _ => "正在准备更新" };
        Message.Text = state.Message;
        Progress.IsIndeterminate = !state.Finished;
        Progress.Value = state.State == "complete" ? 100 : 0;
        ErrorText.Text = state.Error;
        ErrorText.Visibility = state.Error is null ? Visibility.Collapsed : Visibility.Visible;
        Retry.Visibility = state.State == "failed" ? Visibility.Visible : Visibility.Collapsed;
        CloseButton.IsEnabled = state.Finished;
    }
    private async void RetryClick(object sender, RoutedEventArgs e)
    {
        try
        {
            if (AgentInstallQueue.Read(session.Options.ProfileDirectory, session.Id) is { Finished: true, State: not "complete" })
                await LocalRpc.CallAsync(LocalRpc.GuardianPipe(session.Options.ProfileDirectory),
                    LocalRpc.Request("installation", "retry", new { id = session.Id }), CancellationToken.None);
            await RunAsync();
        }
        catch (Exception error) { ErrorText.Text = error.Message; ErrorText.Visibility = Visibility.Visible; }
    }
    private void RecordsClick(object sender, RoutedEventArgs e) => Process.Start(new ProcessStartInfo("explorer.exe", AgentInstallClient.Sessions(session.Options.ProfileDirectory)) { UseShellExecute = true });
    private void CloseClick(object sender, RoutedEventArgs e) => Close();
    private void OnClosing(object? sender, CancelEventArgs e)
    {
        if (!running) return;
        e.Cancel = true;
        Message.Text = "升级任务正在进行，完成后会自动打开正式程序。";
    }
}
