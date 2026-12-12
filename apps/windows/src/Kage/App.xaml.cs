using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using System.Threading;
using Kage.Core;
using Kage.Platform;
using Kage.Shell;

namespace Kage;
public partial class App : Application
{
    private Mutex? instance;
    private bool ownsInstance;
    private AgentRuntime? runtime;
    private AgentPipeServer? pipe;
    private MainWindow? window;
    private bool exiting;
    private AgentLifecycleLog? lifecycle;
    private System.Windows.Threading.DispatcherTimer? heartbeat;
    protected override async void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);
        if (e.Args.Length == 3 && e.Args[0] == "--install-session" && e.Args[1] == "--request")
        {
            AgentInstallSession? session = null;
            try
            {
                session = AgentInstallClient.Load(Path.GetFullPath(e.Args[2]));
                if (session.ShowWindow)
                {
                    var installation = new InstallationWindow(session);
                    installation.Closed += (_, _) => {
                        try { ScheduledAgentProcess.Remove(session.TaskName); } catch (Exception error) { Debug.WriteLine(error.GetType().Name); }
                        Shutdown(AgentGuardianControl.Read<AgentInstallSessionState>(AgentInstallClient.StatePath(session))?.State == "complete" ? 0 : 1);
                    };
                    installation.Show();
                    await installation.RunAsync();
                }
                else
                {
                    await AgentInstallClient.RunAsync(session, _ => { }, CancellationToken.None);
                    try { ScheduledAgentProcess.Remove(session.TaskName); } catch (Exception error) { Debug.WriteLine(error.GetType().Name); }
                    Shutdown(AgentGuardianControl.Read<AgentInstallSessionState>(AgentInstallClient.StatePath(session))?.State == "complete" ? 0 : 1);
                }
            }
            catch (Exception error)
            {
                if (session is not null)
                    AgentGuardianControl.Write(AgentInstallClient.StatePath(session), new AgentInstallSessionState(session.Id, "failed", "升级程序未能启动。", Environment.ProcessId, Error: error.Message));
                Shutdown(1);
            }
            return;
        }
        if (e.Args.Length == 6 && e.Args[0] == "--notify-agent-update" && e.Args[1] == "--data-dir" && e.Args[3] == "--event" && e.Args[5] == "--json")
        {
            CliConsole.Initialize();
            try
            {
                var notice = AgentGuardianControl.Read<AgentUpdateNotifications.Notice>(Path.GetFullPath(e.Args[4])) ?? throw new IOException("Missing update event.");
                var status = await AgentUpdateNotifications.RecordAsync(Path.GetFullPath(e.Args[2]), notice);
                FinishCommand(CommandReply.Success(new { status }), true);
            }
            catch (Exception error) { FinishCommand(CommandReply.Failure(1, "update_notification_failed", error.GetType().Name), true); }
            return;
        }
        if (e.Args.Length == 7 && e.Args[0] == "--guardian-standby" && e.Args[1] == "--config"
            && e.Args[3] == "--handoff" && e.Args[5] == "--parent")
        {
            try { await GuardianHandoff.RunAsync(Path.GetFullPath(e.Args[2]), e.Args[4], int.Parse(e.Args[6])); Shutdown(); }
            catch { Shutdown(1); }
            return;
        }
        if (e.Args.Length == 3 && e.Args[1] == "--config" && e.Args[0] is "--guardian" or "--start-guardian" or "--stop-guardian")
        {
            try
            {
                var configuration = Path.GetFullPath(e.Args[2]);
                var options = AgentGuardianControl.Read<AgentGuardianOptions>(configuration) ?? throw new IOException("守护配置不存在。");
                options.Validate();
                var stop = AgentGuardianControl.FileFor(options.ProfileDirectory, "stop");
                if (e.Args[0] == "--guardian") await AgentGuardian.RunAsync(configuration);
                else if (e.Args[0] == "--stop-guardian") File.WriteAllText(stop, "stop");
                else
                {
                    File.Delete(stop);
                    using var guardian = DetachedAgentProcess.Start(Environment.ProcessPath!, ["--guardian", "--config", configuration], breakAway: true);
                    CliConsole.Initialize(); CliConsole.Write(CommandReply.Success(new { processId = guardian.Id }), true);
                }
                Shutdown();
            }
            catch (Exception error)
            {
                CliConsole.Initialize(); CliConsole.Write(CommandReply.Failure(1, "guardian_failed", error.GetType().Name), true); Shutdown(1);
            }
            return;
        }
        // Installation preflight runs in the candidate binary, never forwards
        // to the installed Agent, and does not acquire its instance mutex.
        if (e.Args.Length == 4 && e.Args[0] == "--check-server-version" && e.Args[1] == "--data-dir" && e.Args[3] == "--json")
        {
            CliConsole.Initialize();
            CommandReply reply;
            try
            {
                var settings = new AgentSettingsStore(Path.GetFullPath(e.Args[2])).Load();
                settings.ValidateDirectPort();
                // A first, offline installation has no server contract to check yet.
                var warning = settings.Url.Length == 0 && settings.Username.Length == 0 ? null
                    : await CheckConfiguredServerAsync(settings);
                reply = warning is null ? CommandReply.Success(new { compatible = true }, "服务端版本兼容，可以更新 Agent。")
                    : CommandReply.Failure(3, "server_incompatible", warning + " Agent 未更新，请先更新服务端。");
            }
            catch (Exception error) when (error is System.Net.Http.HttpRequestException or OperationCanceledException)
            { reply = CommandReply.Failure(4, "server_version_unavailable", "无法确认服务端版本，Agent 未更新。请恢复服务器连接后重试。"); }
            catch (Exception)
            { reply = CommandReply.Failure(3, "server_version_check_failed", "无法完成服务端版本检查，Agent 未更新。请检查当前服务器配置。"); }
            FinishCommand(reply, true);
            return;
        }
        if (e.Args.Length == 5 && e.Args[0] == "--refresh-guardian" && e.Args[1] == "--config" && e.Args[3] == "--sha256")
        {
            try { await AgentGuardianRefresh.RunAsync(Path.GetFullPath(e.Args[2]), e.Args[4]); Shutdown(); }
            catch { Shutdown(1); }
            return;
        }
        if (e.Args.Length > 0 && e.Args[0] == "--launch-agent")
        {
            try
            {
                if (e.Args.Length == 6 && e.Args[1] == "--target" && e.Args[3] == "--data-dir" && e.Args[5] == "--json")
                {
                    using var launched = DetachedAgentProcess.Start(e.Args[2], ["--background", "--data-dir", Path.GetFullPath(e.Args[4])], breakAway: true);
                    CliConsole.Initialize(); CliConsole.Write(CommandReply.Success(new { processId = launched.Id }), true);
                }
                else throw new ArgumentException("Invalid independent process arguments.");
                Shutdown();
            }
            catch (Exception error)
            {
                CliConsole.Initialize(); CliConsole.Write(CommandReply.Failure(1, "agent_launch_failed", error.Message), true); Shutdown(1);
            }
            return;
        }
        CliInvocation invocation;
        try { invocation = CliParser.Parse(e.Args); }
        catch (Exception error)
        {
            CliConsole.Initialize();
            FinishCommand(CommandReply.Failure(2, "invalid_arguments", error.Message), e.Args.Contains("--json")); return;
        }
        if (invocation.Request is not null)
        {
            CliConsole.Initialize();
            if (invocation.Request.Command == "pbcopy")
            {
                var copied = await ClipboardPipe.CopyAsync(invocation.Request, Console.OpenStandardInput(),
                    Console.OpenStandardOutput(), Console.IsInputRedirected);
                if (copied.ExitCode != 0) FinishCommand(copied, false);
                else Shutdown(0);
                return;
            }
            CommandReply reply;
            try { reply = await RunCommandAsync(invocation); }
            catch (AgentActionException error) when (invocation.Request.Command == "secret add")
            { reply = CommandReply.Failure(1, error.Code, error.Message); }
            catch (Exception error) when (error is OperationCanceledException or TimeoutException)
            { reply = CommandReply.Failure(4, "timeout", "命令超时，结果可能尚未确认，请查询 status 后重试。"); }
            catch (UnauthorizedAccessException)
            { reply = CommandReply.Failure(3, "instance_unavailable", "无法连接当前用户实例，请使用与 Agent 相同的 Windows 权限运行 CLI。"); }
            catch (Exception error) { reply = CommandReply.Failure(1, "operation_failed", error.Message); }
            FinishCommand(reply, invocation.Json); return;
        }
        if (!invocation.Background)
        {
            try
            {
                if (AgentInstallClient.NeedsInstallation(Environment.ProcessPath!, invocation.Profile.Store.DirectoryPath))
                {
                    var session = AgentInstallClient.Begin(Environment.ProcessPath!, invocation.Profile.Store.DirectoryPath, showWindow: true);
                    var result = await AgentInstallClient.WaitAsync(session, CancellationToken.None);
                    Shutdown(result.State == "complete" ? 0 : 1); return;
                }
            }
            catch (Exception error) { MessageBox.Show("无法准备 Kage 更新：" + error.Message, "Kage"); Shutdown(1); return; }
        }
        try
        {
            instance = new Mutex(false, invocation.Profile.MutexName);
            var ownerDeadline = DateTime.UtcNow.AddSeconds(5);
            while (!TryOwnInstance())
            {
                var forwarded = await AgentPipeClient.TrySendAsync(invocation.Profile, new AgentCommand(invocation.Background ? "status" : "show", new()));
                if (forwarded is not null) { Shutdown(); return; }
                if (DateTime.UtcNow >= ownerDeadline)
                {
                    if (!invocation.Background) MessageBox.Show("Kage 已在运行，但本机控制接口不可用。若运行的是旧版，请先退出旧版再重试。", "Kage");
                    Shutdown(3); return;
                }
                await Task.Delay(100);
            }
            AgentGuardianControl.Resume(invocation.Profile.Store.DirectoryPath);
            lifecycle = new AgentLifecycleLog(invocation.Profile.Store.DirectoryPath, invocation.Background);
            DispatcherUnhandledException += OnDispatcherUnhandledException;
            AppDomain.CurrentDomain.UnhandledException += OnUnhandledException;
            AppDomain.CurrentDomain.ProcessExit += OnProcessExit;
            TaskScheduler.UnobservedTaskException += OnUnobservedTaskException;
            heartbeat = new System.Windows.Threading.DispatcherTimer { Interval = TimeSpan.FromSeconds(30) };
            heartbeat.Tick += (_, _) => lifecycle.Heartbeat();
            heartbeat.Start();
            runtime = new AgentRuntime(invocation.Profile.Store, true);
            runtime.ShowRequested += () => Dispatcher.InvokeAsync(ShowMainWindow);
            await runtime.InitializeAsync(autoConnect: true);
            pipe = new AgentPipeServer(invocation.Profile, runtime, () => Dispatcher.InvokeAsync(async () => await ExitHostedAsync(reason: "cli_exit")));
            window = new MainWindow(runtime, () => ExitHostedAsync(reason: "tray_exit"));
            if (!invocation.Background) ShowMainWindow();
            lifecycle.Ready();
        }
        catch (Exception error)
        {
            lifecycle?.Exception("startup", error, terminating: true);
            if (!invocation.Background) MessageBox.Show("Kage 启动失败：" + error.Message, "Kage");
            await ExitHostedAsync(1, "startup_failed");
        }
    }
    private void FinishCommand(CommandReply reply, bool json)
    {
        try { CliConsole.Write(reply, json); }
        catch (IOException) { Shutdown(reply.ExitCode == 0 ? 1 : reply.ExitCode); return; }
        Shutdown(reply.ExitCode);
    }
    private static Task<string?> CheckConfiguredServerAsync(AgentSettings settings)
    {
        settings.ValidateConnectionSettings();
        return ServerCompatibility.CheckAsync(settings.Origin(), CancellationToken.None, forInstallation: true);
    }
    private bool TryOwnInstance()
    {
        if (ownsInstance) return true;
        try { ownsInstance = instance!.WaitOne(0); }
        catch (AbandonedMutexException) { ownsInstance = true; }
        return ownsInstance;
    }
    private async Task<CommandReply> RunCommandAsync(CliInvocation invocation)
    {
        var request = invocation.Request!;
        if (request.Command == "help") return CliHelp.Reply(request.Options.GetValueOrDefault("topic", ""));
        if (request.Command == "install")
        {
            var session = AgentInstallClient.Begin(Environment.ProcessPath!, invocation.Profile.Store.DirectoryPath,
                showWindow: !invocation.Json, request.Options.GetValueOrDefault("directory"));
            var result = await AgentInstallClient.WaitAsync(session, CancellationToken.None);
            return result.State == "complete" ? CommandReply.Success(result, "安装完成。")
                : CommandReply.Failure(1, "installation_failed", result.Error ?? result.Message);
        }
        if (request.Command == "install-status")
        {
            var id = request.Options["id"];
            var state = AgentGuardianControl.Read<AgentInstallSessionState>(System.IO.Path.Combine(
                AgentInstallClient.Sessions(invocation.Profile.Store.DirectoryPath), id + ".status.json"));
            return state is null ? CommandReply.Failure(1, "installation_missing", "升级任务不存在。") : CommandReply.Success(state);
        }
        // Query results can exceed the control pipe's 64 KiB frame limit. Read directly
        // with this Windows user's protected Agent identity, without replacing live sockets.
        if (request.Command.StartsWith("server ", StringComparison.Ordinal))
            return await AgentDataQuery.ExecuteAsync(invocation.Profile.Store.Load(), request, CancellationToken.None);
        if (request.Command == "secret add")
        {
            using var input = Console.OpenStandardInput();
            using var inputDeadline = new CancellationTokenSource(TimeSpan.FromSeconds(20));
            request = request with { SecretInput = await SecretCli.ReadInputAsync(input, Console.IsInputRedirected, inputDeadline.Token) };
        }
        instance = new Mutex(false, invocation.Profile.MutexName);
        var deadline = DateTime.UtcNow.AddSeconds(5);
        while (true)
        {
            var forwarded = await AgentPipeClient.TrySendAsync(invocation.Profile, request);
            if (forwarded is not null) return forwarded;
            if (TryOwnInstance())
            {
                if (request.Command == "connect")
                {
                    invocation.Profile.Store.Load().Validate();
                    instance.ReleaseMutex(); ownsInstance = false;
                    try { StartBackground(invocation.Profile); }
                    catch (System.ComponentModel.Win32Exception error) when (error.NativeErrorCode == 5)
                    {
                        return CommandReply.Failure(3, "background_launch_denied",
                            "Windows 禁止当前命令独立启动后台 Agent（错误 5）。请从桌面或托盘启动 Kage，再使用 CLI 连接。");
                    }
                    return await SendUntilReadyAsync(invocation.Profile, request, TimeSpan.FromSeconds(20))
                        ?? CommandReply.Failure(3, "instance_unavailable", "后台实例未能就绪，请检查配置或先退出旧版本。");
                }
                await using var local = new AgentRuntime(invocation.Profile.Store, false);
                await local.InitializeAsync(autoConnect: false);
                return await local.ExecuteAsync(request);
            }
            if (DateTime.UtcNow >= deadline) return CommandReply.Failure(3, "instance_unavailable", "实例正在启动、忙碌或不支持 CLI，请稍后重试；旧版需先退出。");
            await Task.Delay(100);
        }
    }
    private static async Task<CommandReply?> SendUntilReadyAsync(AgentProfile profile, AgentCommand request, TimeSpan timeout)
    {
        var deadline = DateTime.UtcNow + timeout;
        while (DateTime.UtcNow < deadline)
        {
            var response = await AgentPipeClient.TrySendAsync(profile, request, 250);
            if (response is not null) return response;
            await Task.Delay(100);
        }
        return null;
    }
    private static void StartBackground(AgentProfile profile)
    {
        var executable = Environment.ProcessPath ?? throw new InvalidOperationException("无法找到 Kage 可执行文件。");
        var arguments = new List<string>();
        if (string.Equals(Path.GetFileNameWithoutExtension(executable), "dotnet", StringComparison.OrdinalIgnoreCase))
            arguments.Add(Path.Combine(AppContext.BaseDirectory, "Kage.dll"));
        arguments.AddRange(["--background", "--data-dir", profile.Store.DirectoryPath]);
        // A CLI launched by a task runner belongs to its temporary Windows job.
        // The Agent must outlive that job as well as the CLI's standard handles.
        using var process = DetachedAgentProcess.Start(executable, arguments.ToArray(), breakAway: true);
    }
    private void ShowMainWindow()
    {
        if (runtime is null || exiting) return;
        if (window is null) window = new MainWindow(runtime, () => ExitHostedAsync(reason: "tray_exit"));
        window.ShowWindow();
    }
    private async Task ExitHostedAsync(int exitCode = 0, string reason = "application_shutdown")
    {
        if (exiting) return;
        exiting = true;
        if (runtime is not null && reason is "cli_exit" or "tray_exit")
            AgentGuardianControl.ManualExit(runtime.Store.DirectoryPath, Environment.ProcessId);
        lifecycle?.ExitRequested(reason);
        window?.DisposeForExit();
        if (pipe is not null) await pipe.DisposeAsync();
        if (runtime is not null) await runtime.DisposeAsync();
        Shutdown(exitCode);
    }
    protected override void OnExit(ExitEventArgs e)
    {
        heartbeat?.Stop();
        lifecycle?.Complete(e.ApplicationExitCode);
        if (ownsInstance) instance?.ReleaseMutex();
        instance?.Dispose();
        base.OnExit(e);
    }
    protected override void OnSessionEnding(SessionEndingCancelEventArgs e)
    {
        base.OnSessionEnding(e);
        if (!e.Cancel) lifecycle?.ExitRequested(e.ReasonSessionEnding == ReasonSessionEnding.Logoff ? "windows_logoff" : "windows_shutdown");
    }
    private void OnDispatcherUnhandledException(object sender, System.Windows.Threading.DispatcherUnhandledExceptionEventArgs e)
        => lifecycle?.Exception("dispatcher", e.Exception, terminating: true);
    private void OnUnhandledException(object sender, UnhandledExceptionEventArgs e)
        => lifecycle?.Exception("app_domain", e.ExceptionObject as Exception, e.IsTerminating);
    private void OnUnobservedTaskException(object? sender, UnobservedTaskExceptionEventArgs e)
        => lifecycle?.Exception("unobserved_task", e.Exception, terminating: false);
    private void OnProcessExit(object? sender, EventArgs e)
        => lifecycle?.ProcessExited(Environment.ExitCode);
}
