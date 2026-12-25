using System;
using System.Collections.Generic;
using System.IO;
using System.Security.Cryptography;
using System.Threading;
using System.Threading.Tasks;
using Kage.Platform;

namespace Kage.Core;

public sealed class AgentRuntime : IAsyncDisposable
{
    public AgentSettingsStore Store { get; }
    public SystemMetrics Metrics { get; } = new();
    public GuardianConnection Connection { get; }
    internal WorkshopService Workshop { get; }
    public event Action<string>? StatusChanged;
    public event Action<AgentSettings, bool>? SettingsChanged;
    public event Action<Metrics>? MetricsReceived;
    public event Action? ShowRequested;
    private readonly SemaphoreSlim operations = new(1, 1);
    private readonly bool running;
    private string? configurationError;
    private readonly CodexUsage codexUsage;
    private readonly AgentDispatcher dispatcher;
    private readonly ResourceHistorySampler resourceHistorySampler;
    internal AndroidManager Android => dispatcher.Android;
    private readonly LocalRpcServer? rpc;
    private readonly AgentLanEndpoint lan;
    internal DevicePairing Pairing => lan.Pairing!;
    internal int DevicePort => lan.Port;
    private readonly SecretStore secrets;
    private WorkshopLocalServer? devices;

    public AgentRuntime(AgentSettingsStore store, bool running)
    {
        Store = store; this.running = running;
        codexUsage = new CodexUsage(cachePath: Path.Combine(store.DirectoryPath, "codex-usage.json"));
        var history = new ResourceHistory(Path.Combine(store.DirectoryPath, "resource-history"));
        resourceHistorySampler = new ResourceHistorySampler(history, Metrics);
        dispatcher = new AgentDispatcher(Metrics, codexUsage: codexUsage, dataDirectory: store.DirectoryPath, resourceHistory: history);
        Connection = new GuardianConnection(store.DirectoryPath);
        secrets = dispatcher.Secrets;
        lan = new AgentLanEndpoint(dispatcher, new SecretCommands(secrets)) { Pairing = new DevicePairing(store.DirectoryPath, dispatcher) };
        dispatcher.StreamOrigin = () => Store.Load().Origin();
        dispatcher.StreamPort = () => lan.Port;
        lan.OpenStream = (id, socket, token) => Android.Video.AcceptAsync(id, socket, token);
        dispatcher.LanSnapshot = lan.Snapshot;
        dispatcher.IssueSecretTicket = lan.IssueSecretTicket;
        Workshop = new WorkshopService(store.DirectoryPath, codexUsage, prewarmWorkers: running);
        Workshop.Dispatcher.ConfigurationCall = async (method, parameters, token) => {
            if (method == "settings.origins.read") { CodexJson.Keys(parameters); return new { origins = Store.Load().WorkshopOrigins }; }
            CodexJson.Keys(parameters, "origins");
            if (!parameters.TryGetProperty("origins", out var value) || value.ValueKind != System.Text.Json.JsonValueKind.String) throw CodexJson.Invalid();
            var origins = value.GetString() ?? "";
            if (origins.Length > 4096) throw CodexJson.Invalid();
            await UpdateConfigurationAsync(null, null, false, token: token, workshopOrigins: origins);
            return new { origins = Store.Load().WorkshopOrigins };
        };
        Connection.StatusChanged += text =>
        {
            if (Connection.Status is { State: "connected", AgentId: { Length: > 0 } id })
            {
                try { Pairing.Registered(id); }
                catch (Exception error) when (error is IOException or UnauthorizedAccessException)
                { StatusChanged?.Invoke("无法保存设备 ID，请检查配置目录权限。"); return; }
            }
            StatusChanged?.Invoke(text);
        };
        dispatcher.MetricsReceived += value => MetricsReceived?.Invoke(value);
        if (running) rpc = new LocalRpcServer(LocalRpc.MainPipe(store.DirectoryPath), HandleLocalAsync,
            LocalRpcLog.ForProfile(store.DirectoryPath, "main"));
    }
    private async Task ConfigureListenersAsync(AgentSettings settings)
    {
        settings.ValidateDirectPort();
        await Workshop.ConfigureLocalAsync(settings.DirectPort);
        if ((devices?.Port ?? 0) == settings.DevicePort && devices?.IsListening != false) return;
        lan.Port = 0;
        Pairing.Cancel();
        lan.ClearSecretTickets();
        if (devices != null) { await devices.DisposeAsync(); devices = null; }
        if (settings.DevicePort != 0)
            devices = new WorkshopLocalServer(Workshop.Dispatcher, settings.DevicePort, () => null, Store.DirectoryPath, lan: lan, deviceOnly: true, profileDirectory: Store.DirectoryPath);
        lan.Port = devices?.Port ?? 0;
    }
    public async Task InitializeAsync(bool autoConnect)
    {
        if (running) { codexUsage.Start(); resourceHistorySampler.Start(); }
        try
        {
            var saved = Store.Load();
            saved.ValidateDirectPort();
            if (running)
            {
                try { await ConfigureListenersAsync(saved); Workshop.ConfigurationError = null; }
                catch (Exception) { Workshop.ConfigurationError = "代码工坊局域网端口启动失败，请检查端口配置。"; }
            }
            if (autoConnect && saved.Url.Length > 0) { saved.Validate(); await Connection.StartAsync(saved); }
        }
        catch (Exception) { configurationError = "配置读取失败或配置不完整，请检查服务器设置。"; StatusChanged?.Invoke(configurationError); }
    }
    public object PublicSettings()
    {
        var value = Store.Load();
        string? keyId = null;
        if (value.PrivateKey.Length > 0) { using var rsa = RSA.Create(); rsa.ImportFromPem(value.PrivateKey); keyId = AgentSettings.KeyId(rsa); }
        return new { url = value.Url, account = value.Username, directPort = value.DirectPort, devicePort = value.DevicePort, workshopOrigins = value.WorkshopOrigins, hasPrivateKey = value.PrivateKey.Length > 0, keyId };
    }
    public object Status()
    {
        var connection = Connection.Status;
        return new { running, processId = running ? Environment.ProcessId : (int?)null,
            connectionState = !running ? "stopped" : configurationError is not null ? "configuration_error" : connection.State,
            message = configurationError ?? (!running ? "后台实例未运行。" : connection.Message), agentId = connection.AgentId, direct = Workshop.DirectStatus, devices = new { listening = devices?.IsListening == true, port = devices?.Port ?? 0 }, workshop = Workshop.Status, configuration = PublicSettings() };
    }
    public async Task UpdateConfigurationAsync(string? url, string? account, bool connect, bool reloadForm = true, CancellationToken token = default, int? directPort = null, int? devicePort = null, string? workshopOrigins = null)
    {
        await operations.WaitAsync(token);
        try
        {
            var current = Store.Load();
            var next = current with { Url = url is null ? current.Url : url.Trim().TrimEnd('/'), Username = account?.Trim() ?? current.Username, DirectPort = directPort ?? current.DirectPort, DevicePort = devicePort ?? current.DevicePort, WorkshopOrigins = workshopOrigins ?? current.WorkshopOrigins };
            if (url != null || account != null || connect) next.ValidateConnectionSettings();
            else next.ValidateDirectPort();
            if (connect) next.Validate();
            if (url != null || account != null || connect) await Connection.StopAsync(token);
            if (url != null || account != null) lan.ClearSecretTickets();
            token.ThrowIfCancellationRequested();
            if (running) await ConfigureListenersAsync(next);
            Store.Save(next); configurationError = null;
            SettingsChanged?.Invoke(next, reloadForm);
            if (connect) await Connection.StartAsync(next);
        }
        finally { operations.Release(); }
    }
    public async Task UpdatePrivateKeyAsync(string pem, bool reloadForm = true)
    {
        await operations.WaitAsync();
        try { await SaveKeyLockedAsync(AgentKeys.NormalizePrivateKey(pem), reloadForm, CancellationToken.None); }
        finally { operations.Release(); }
    }
    private async Task SaveKeyLockedAsync(string pem, bool reloadForm, CancellationToken token)
    {
        var current = Store.Load();
        await Connection.StopAsync(token);
        lan.ClearSecretTickets();
        token.ThrowIfCancellationRequested();
        var next = current with { PrivateKey = pem };
        Store.Save(next); configurationError = null;
        SettingsChanged?.Invoke(next, reloadForm);
        StatusChanged?.Invoke("设备密钥已保存，请登记服务端公钥后重新连接。");
    }
    public async Task ClearAsync()
    {
        await operations.WaitAsync();
        try
        {
            await Connection.StopAsync();
            lan.ClearSecretTickets();
            var next = Store.Load() with { Url = "", Username = "", PrivateKey = "" };
            Store.Save(next); configurationError = null;
            SettingsChanged?.Invoke(next, true);
        }
        finally { operations.Release(); }
    }
    public async Task<CommandReply> ExecuteAsync(AgentCommand request, CancellationToken token = default)
    {
        try
        {
            CliParser.Validate(request);
            if (request.Command == "help") return CliHelp.Reply(request.Options.GetValueOrDefault("topic", ""));
            if (request.Command.StartsWith("secret ", StringComparison.Ordinal))
                return await SecretCli.ExecuteAsync(secrets, request, token);
            if (request.Command == "notifications import")
            {
                WorkshopPushService.Import(Store.DirectoryPath, request.Options["config"]);
                return CommandReply.Success(new { configured = true }, "工坊推送凭据已导入并加密保存。");
            }
            if (request.Command == "metrics")
            {
                var result = await Metrics.SampleAsync(token); MetricsReceived?.Invoke(result);
                var network = result.Network;
                var networkText = network?.Available == true
                    ? $"下行：{NetworkTraffic.FormatRate(network.DownloadBytesPerSecond)}\n上行：{NetworkTraffic.FormatRate(network.UploadBytesPerSecond)}"
                    : "网络：" + (network?.Message ?? "暂不可用");
                return CommandReply.Success(result, $"CPU：{result.CpuUsagePercent:F1}%\n内存：{result.MemoryUsagePercent:F1}%\n{networkText}\n采样：{result.SampledAt}");
            }
            if (request.Command == "config set")
            {
                int? directPort = request.Options.TryGetValue("direct-port", out var portText) ? int.Parse(portText) : null;
                await UpdateConfigurationAsync(request.Options.GetValueOrDefault("url"), request.Options.GetValueOrDefault("account"), false, token: token, directPort: directPort,
                    devicePort: request.Options.TryGetValue("device-port", out var deviceText) ? int.Parse(deviceText) : null, workshopOrigins: request.Options.GetValueOrDefault("workshop-origins"));
                return CommandReply.Success(PublicSettings(), "配置已加密保存。请使用 connect 连接服务器。");
            }
            await operations.WaitAsync(token);
            try
            {
                switch (request.Command)
                {
                    case "status": return CommandReply.Success(Status(), System.Text.Json.JsonSerializer.Serialize(Status(), CliWire.Json));
                    case "config show": return CommandReply.Success(PublicSettings(), System.Text.Json.JsonSerializer.Serialize(PublicSettings(), CliWire.Json));
                    case "key generate":
                    case "key import":
                        if (Store.Load().PrivateKey.Length > 0 && !request.Options.ContainsKey("force"))
                            return CommandReply.Failure(1, "key_exists", "已有设备密钥。如需替换并断开旧连接，请显式使用 --force。");
                        var key = request.Command == "key generate" ? await Task.Run(AgentKeys.GeneratePrivateKey, token)
                            : AgentKeys.NormalizePrivateKey(await File.ReadAllTextAsync(request.Options["input"], token));
                        await SaveKeyLockedAsync(key, true, token);
                        return CommandReply.Success(PublicSettings(), "设备密钥已生成或导入，并立即加密保存。请导出公钥登记到服务端。");
                    case "key export-public":
                        var settings = Store.Load();
                        if (settings.PrivateKey.Length == 0) return CommandReply.Failure(1, "key_missing", "尚无设备密钥，请先运行 key generate。");
                        var publicPem = AgentKeys.ExportPublicKey(settings.PrivateKey);
                        using (var rsa = RSA.Create())
                        {
                            rsa.ImportFromPem(settings.PrivateKey);
                            var keyId = AgentSettings.KeyId(rsa);
                            if (!request.Options.TryGetValue("output", out var output)) return CommandReply.Success(new { publicKeyPem = publicPem, keyId }, publicPem);
                            output = Path.GetFullPath(output);
                            if (string.Equals(output, Store.SettingsPath, StringComparison.OrdinalIgnoreCase)) throw new ArgumentException("不能用公钥覆盖设备配置文件。");
                            using var stream = new FileStream(output, request.Options.ContainsKey("force") ? FileMode.Create : FileMode.CreateNew, FileAccess.Write);
                            var bytes = System.Text.Encoding.UTF8.GetBytes(publicPem + "\n"); await stream.WriteAsync(bytes, token);
                            return CommandReply.Success(new { path = output, keyId }, "公钥已导出：" + output);
                        }
                    case "connect":
                        if (!running) return CommandReply.Failure(3, "instance_unavailable", "需要后台实例保持连接。");
                        var connectionSettings = Store.Load(); connectionSettings.Validate(); configurationError = null;
                        await Connection.StartAsync(connectionSettings);
                        return CommandReply.Success(Status(), "已发起连接；请使用 status 查看身份验证结果。");
                    case "disconnect":
                        await Connection.StopAsync(token);
                        lan.ClearSecretTickets();
                        return CommandReply.Success(Status(), "已断开连接，并停止自动重试。");
                    case "exit": return CommandReply.Success(new { exiting = running }, running ? "正在退出后台实例。" : "后台实例未运行。");
                    case "show": ShowRequested?.Invoke(); return CommandReply.Success(Status(), "已请求打开 Kage 窗口。");
                    default: throw new CliUsageException("未知命令。");
                }
            }
            finally { operations.Release(); }
        }
        catch (CliUsageException error) { return CommandReply.Failure(2, "invalid_arguments", error.Message); }
        catch (AgentActionException error) when (request.Command.StartsWith("secret ", StringComparison.Ordinal))
        { return CommandReply.Failure(1, error.Code, error.Message); }
        catch (OperationCanceledException) { return CommandReply.Failure(4, "timeout", "操作超时，结果可能尚未确认，请查询状态后重试。"); }
        catch (Exception error) { return CommandReply.Failure(1, "operation_failed", error.Message); }
    }
    private async Task HandleLocalAsync(LocalRequest request, Func<object?, Task> publish, CancellationToken token)
    {
        if (request.Kind == "agent")
        {
            await publish(await dispatcher.InvokeAsync(request.Method, request.Version, request.Parameters, token));
            return;
        }
        if (request.Version != 1) throw new AgentActionException("unsupported_method", "不支持的本机通信版本。");
        if (request.Kind == "telemetry")
        { await dispatcher.RunTelemetryAsync((method, data) => publish(new { method, data }), token); return; }
        var workshop = Workshop.Dispatcher;
        switch (request.Kind)
        {
            case "workshop.registration":
                await publish(Workshop.Registration); break;
            case "workshop":
                await publish(await workshop.CallAsync(request.Method, request.Parameters, token)); break;
            case "workshop.watch": await workshop.WatchAsync(request.Parameters, value => publish(value), token); break;
            case "workshop.terminals":
                if (string.IsNullOrEmpty(request.Scope)) throw new AgentActionException("invalid_params", "通知上下文为空。");
                await workshop.WatchTerminalsAsync(request.Scope,
                    value => publish(new LocalWorkshopTerminal(value.OperationId, value)), token); break;
            case "workshop.ack":
                await workshop.AcknowledgeTerminalAsync(request.Scope ?? "", request.Parameters.GetProperty("id").GetString()!,
                    request.Parameters.GetProperty("questionId").GetString()!, token);
                await publish(new { acknowledged = true }); break;
            default: throw new AgentActionException("unsupported_method", "主进程不处理此类请求。");
        }
    }
    public async ValueTask DisposeAsync()
    {
        await resourceHistorySampler.DisposeAsync();
        if (rpc is not null) await rpc.DisposeAsync();
        await Connection.DisposeAsync();
        if (devices != null) await devices.DisposeAsync();
        await Workshop.DisposeAsync();
        await dispatcher.DisposeAsync();
        await codexUsage.DisposeAsync();
    }
}
