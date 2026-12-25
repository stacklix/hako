using System;
using System.IO;
using System.Collections.Generic;
using System.Linq;
using System.Net.WebSockets;
using System.Security.Authentication;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using Kage.Platform;

namespace Kage.Core;

public sealed class AgentConnection : IAsyncDisposable
{
    private const int ProtocolVersion = 4;
    public sealed record ConnectionState(string State, string Message, string? AgentId = null);
    private volatile ConnectionState status = new("disconnected", "未连接");
    public ConnectionState Status => status;
    public event Action<string>? StatusChanged;
    public string? CompatibilityWarning { get; private set; }
    public event Action<Metrics>? MetricsReceived;
    private readonly IAgentDispatcher dispatcher;
    private readonly SemaphoreSlim writing = new(1, 1);
    private CancellationTokenSource? lifetime;
    private Task? running;
    private volatile ClientWebSocket? activeSocket;
    private readonly LocalRpcLog? diagnostics;
    private static readonly TimeSpan CleanupTimeout = TimeSpan.FromSeconds(5);
    private readonly Func<CancellationToken, Task>? openWorkshop;
    public static readonly JsonSerializerOptions Json = new() { PropertyNamingPolicy = JsonNamingPolicy.CamelCase };
    public AgentConnection(SystemMetrics metrics, CodexUsage? codexUsage = null, string? dataDirectory = null)
    {
        var local = new AgentDispatcher(metrics, codexUsage: codexUsage, dataDirectory: dataDirectory);
        local.MetricsReceived += value => MetricsReceived?.Invoke(value);
        dispatcher = local;
        if (dataDirectory is not null) diagnostics = LocalRpcLog.ForProfile(dataDirectory, "connection");
    }
    internal AgentConnection(IAgentDispatcher dispatcher, Func<CancellationToken, Task>? openWorkshop = null, string? dataDirectory = null)
    {
        this.dispatcher = dispatcher; this.openWorkshop = openWorkshop;
        if (dataDirectory is not null) diagnostics = LocalRpcLog.ForProfile(dataDirectory, "connection");
    }

    internal static object ModuleManifest(object? workshop) => new { workshop, localPowerShell = new { version = 1 } };

    public async Task StartAsync(AgentSettings settings)
    {
        await StopAsync();
        settings.Validate();
        lifetime = new CancellationTokenSource();
        var token = lifetime.Token;
        SetStatus("connecting", "正在连接…");
        running = Task.Run(() => RunAsync(settings, token));
    }
    public async Task StopAsync()
    {
        SetStatus("disconnected", "未连接");
        CompatibilityWarning = null;
        var previous = lifetime;
        if (previous is null) return;
        var cancellation = CleanupAsync("stop_cancel_failed", previous.CancelAsync);
        activeSocket?.Abort();
        try
        {
            if (running is not null) await CleanupAsync("stop_worker_failed", () => running);
            await WaitForCleanupAsync(cancellation);
        }
        finally
        {
            lifetime = null; running = null;
            // A slow cancellation callback still owns this source until it ends.
            _ = DisposeAfterCancellationAsync(previous, cancellation);
            CompatibilityWarning = null;
            SetStatus("disconnected", "未连接");
        }
    }
    public async ValueTask DisposeAsync()
    {
        await StopAsync();
        await dispatcher.DisposeAsync();
    }

    private void SetStatus(string state, string message, string? agentId = null)
    {
        var previous = status.State;
        status = new ConnectionState(state, message, agentId);
        if (previous != state) diagnostics?.Write("state_" + state);
        StatusChanged?.Invoke(message);
    }

    private async Task CleanupAsync(string stage, Func<Task> cleanup)
    {
        try { await cleanup(); }
        catch (OperationCanceledException) { }
        catch (Exception error) when (error is not OutOfMemoryException)
        { diagnostics?.Write(stage, error: error); }
    }

    private async Task WaitForCleanupAsync(Task cleanup)
    {
        try { await cleanup.WaitAsync(CleanupTimeout); }
        catch (TimeoutException error) { diagnostics?.Write("cleanup_timeout", error: error); }
        // CleanupAsync observes late failures; no operation is replayed.
    }

    private static async Task DisposeAfterCancellationAsync(CancellationTokenSource source, Task cancellation)
    {
        try { await cancellation; }
        finally { source.Dispose(); }
    }

    private async Task RunAsync(AgentSettings settings, CancellationToken token)
    {
        try { await RunLoopAsync(settings, token); }
        finally
        {
            // Even an unexpected loop exit must never leave the last authenticated
            // snapshot looking online to the main process and CLI.
            if (status.State == "connected" || token.IsCancellationRequested)
                SetStatus("disconnected", "未连接");
        }
    }

    private async Task RunLoopAsync(AgentSettings settings, CancellationToken token)
    {
        var origin = settings.Origin();
        var uri = new UriBuilder(origin) { Scheme = origin.Scheme == "https" ? "wss" : "ws", Path = "/ws/agent" }.Uri;
        var attempt = 0;
        while (!token.IsCancellationRequested)
        {
            try
            {
                SetStatus("connecting", "正在连接…");
                await ServerCompatibility.CheckAndNotifyAsync(origin, warning =>
                {
                    CompatibilityWarning = warning;
                    SetStatus("connecting",
                        warning is null ? "版本检查通过，正在连接…" : warning + "\n仅提示，正在继续连接…");
                }, token);
                using var socket = new ClientWebSocket();
                activeSocket = socket;
                using (var authTimeout = CancellationTokenSource.CreateLinkedTokenSource(token))
                {
                    authTimeout.CancelAfter(TimeSpan.FromSeconds(10));
                    await socket.ConnectAsync(uri, authTimeout.Token);
                    SetStatus("authenticating", "正在验证身份…");
                    using var rsa = RSA.Create(); rsa.ImportFromPem(settings.PrivateKey);
                    var keyId = AgentSettings.KeyId(rsa);
                    var registration = WorkshopRegistration.Snapshot(settings.DirectPort);
                    var modules = ModuleManifest(openWorkshop is null ? null : new { version = 1, lan = new { addresses = registration.Addresses, port = registration.Port } });
                    await SendAsync(socket, new { type = "hello", version = ProtocolVersion, username = settings.Username, keyId, capabilities = dispatcher.Capabilities, modules, terminalProtocol = 2 }, authTimeout.Token);
                    using var challenge = await ReceiveAsync(socket, authTimeout.Token);
                    if (challenge.RootElement.GetProperty("type").GetString() != "challenge") throw new AuthenticationException("服务端未提供认证挑战。");
                    var payload = Convert.FromBase64String(challenge.RootElement.GetProperty("payload").GetString()!);
                    var expected = $"hako-agent-auth/v{ProtocolVersion}\n" + origin.GetLeftPart(UriPartial.Authority) + "\n" + settings.Username + "\n" + keyId + "\n";
                    if (!Encoding.UTF8.GetString(payload).StartsWith(expected, StringComparison.Ordinal)) throw new AuthenticationException("服务端认证挑战不匹配。");
                    var signature = Convert.ToBase64String(rsa.SignData(payload, HashAlgorithmName.SHA256, RSASignaturePadding.Pss));
                    await SendAsync(socket, new { type = "authenticate", signature }, authTimeout.Token);
                    using var ack = await ReceiveAsync(socket, authTimeout.Token);
                    if (ack.RootElement.GetProperty("type").GetString() != "authenticated") throw new AuthenticationException("认证失败。");
                    token.ThrowIfCancellationRequested();
                    SetStatus("connected", "已连接 · 身份验证通过", ack.RootElement.GetProperty("agentId").GetString());
                }
                attempt = 0;
                var connection = CancellationTokenSource.CreateLinkedTokenSource(token);
                var workers = new List<Task>();
                var requestSlots = new AgentRequestSlots();
                var moduleSlots = new SemaphoreSlim(4, 4);
                CancellationTokenSource? telemetry = null;
                Task? telemetryWorker = null;
                string? telemetryId = null;
                var ssh = new Dictionary<string, AgentSshTunnel>(StringComparer.Ordinal);

                async Task StopTelemetryAsync()
                {
                    if (telemetry is null) return;
                    var previous = telemetry;
                    var worker = telemetryWorker;
                    telemetry = null;
                    telemetryWorker = null;
                    telemetryId = null;
                    try
                    {
                        await CleanupAsync("telemetry_cancel_failed", previous.CancelAsync);
                        if (worker is not null) await CleanupAsync("telemetry_worker_failed", () => worker);
                    }
                    finally { previous.Dispose(); }
                }

                async Task CleanupSessionAsync()
                {
                    try
                    {
                        var cleanup = new List<Task> { CleanupAsync("session_cancel_failed", connection.CancelAsync) };
                        foreach (var terminal in ssh.Values)
                            cleanup.Add(CleanupAsync("terminal_cleanup_failed", () => terminal.DisposeAsync().AsTask()));
                        cleanup.Add(StopTelemetryAsync());
                        cleanup.Add(CleanupAsync("request_cleanup_failed", () => Task.WhenAll(workers)));
                        await Task.WhenAll(cleanup);
                    }
                    finally { connection.Dispose(); moduleSlots.Dispose(); }
                }

                try
                {
                    while (!connection.IsCancellationRequested)
                    {
                        using var receiveTimeout = CancellationTokenSource.CreateLinkedTokenSource(connection.Token);
                        receiveTimeout.CancelAfter(TimeSpan.FromSeconds(65));
                        using var message = await ReceiveAsync(socket, receiveTimeout.Token);
                        var root = message.RootElement;
                        switch (root.GetProperty("type").GetString())
                        {
                            case "ping": await SendAsync(socket, new { type = "pong" }, token); break;
                            case "request":
                                workers.RemoveAll(task => task.IsCompleted);
                                var request = root.Clone();
                                var slot = requestSlots.TryAcquire();
                                if (slot is null)
                                    await SendAsync(socket, new { type = "response", id = request.GetProperty("id").GetString(), error = new { code = "agent_busy", message = "设备繁忙，请稍后重试。" } }, connection.Token);
                                else
                                    workers.Add(Task.Run(async () =>
                                    {
                                        using (slot) await ExecuteRequestAsync(socket, request, connection.Token);
                                    }));
                                break;
                            case "module_open":
                                workers.RemoveAll(task => task.IsCompleted);
                                var opening = root.Clone();
                                if (!await moduleSlots.WaitAsync(0, connection.Token))
                                    await SendAsync(socket, new { type = "module_response", id = root.GetProperty("id").GetString(), error = new { code = "module_busy", message = "模块正在打开，请稍后重试。" } }, connection.Token);
                                else workers.Add(Task.Run(async () => {
                                    try { await OpenModuleAsync(socket, opening, settings, connection.Token); }
                                    finally { moduleSlots.Release(); }
                                }));
                                break;
                            case "telemetry_start":
                                await WaitForCleanupAsync(StopTelemetryAsync());
                                var id = root.GetProperty("id").GetString()!;
                                telemetryId = id;
                                telemetry = CancellationTokenSource.CreateLinkedTokenSource(connection.Token);
                                var telemetryToken = telemetry.Token;
                                telemetryWorker = Task.Run(() => RunTelemetryAsync(socket, id, telemetryToken, connection.Token));
                                break;
                            case "telemetry_stop":
                                if (root.GetProperty("id").GetString() == telemetryId) await WaitForCleanupAsync(StopTelemetryAsync());
                                break;
                            case "ssh_open":
                                foreach (var ended in ssh.Where(pair => pair.Value.IsCompleted).Select(pair => pair.Key).ToArray())
                                {
                                    var terminal = ssh[ended]; ssh.Remove(ended);
                                    await WaitForCleanupAsync(CleanupAsync("terminal_cleanup_failed", () => terminal.DisposeAsync().AsTask()));
                                }
                                var openingSshID = root.GetProperty("id").GetString()!;
                                if (ssh.ContainsKey(openingSshID) || ssh.Count >= AgentSshTunnel.MaxSessions)
                                    await SendAsync(socket, new { type = "ssh_closed", id = openingSshID }, connection.Token);
                                else ssh.Add(openingSshID, new AgentSshTunnel(openingSshID,
                                    (frame, cancellation) => SendAsync(socket, frame, cancellation), connection.Token,
                                    webAdmin: root.TryGetProperty("webAdmin", out var admin) && admin.ValueKind == JsonValueKind.True));
                                break;
                            case "ssh_data":
                                var inputSshID = root.GetProperty("id").GetString()!;
                                if (ssh.TryGetValue(inputSshID, out var inputSsh) &&
                                    (!root.TryGetProperty("kind", out var frameKind) || !frameKind.TryGetInt32(out var kind) ||
                                     !inputSsh.TryWrite(kind, root.GetProperty("data").GetBytesFromBase64())))
                                {
                                    ssh.Remove(inputSshID);
                                    await WaitForCleanupAsync(CleanupAsync("terminal_cleanup_failed", () => inputSsh.DisposeAsync().AsTask()));
                                    await SendAsync(socket, new { type = "ssh_closed", id = inputSshID }, connection.Token);
                                }
                                break;
                            case "ssh_close":
                                var closingSshID = root.GetProperty("id").GetString()!;
                                if (ssh.Remove(closingSshID, out var closingSsh))
                                    await WaitForCleanupAsync(CleanupAsync("terminal_cleanup_failed", () => closingSsh.DisposeAsync().AsTask()));
                                break;
                            default: throw new InvalidDataException("未知的服务端消息。");
                        }
                    }
                }
                finally
                {
                    // Publish loss before callbacks, SSH disposal or request draining:
                    // any of them can fail or take longer than the network teardown.
                    SetStatus(token.IsCancellationRequested ? "disconnected" : "retrying",
                        token.IsCancellationRequested ? "未连接" : "连接中断，等待重连…");
                    socket.Abort();
                    await WaitForCleanupAsync(CleanupSessionAsync());
                }
            }
            catch (AuthenticationException)
            { SetStatus("authentication_failed", "身份验证失败，请检查账号、公钥配置和私钥后重新连接。"); return; }
            catch (OperationCanceledException) when (token.IsCancellationRequested) { return; }
            catch (Exception error) when (error is not OutOfMemoryException)
            {
                SetStatus("retrying", "连接中断，等待重连…");
                diagnostics?.Write("connection_failed", error: error);
            }
            finally { activeSocket = null; }
            attempt = Math.Min(attempt + 1, 5);
            try { await Task.Delay(TimeSpan.FromSeconds(Math.Min(30, Math.Pow(2, attempt)) + Random.Shared.NextDouble()), token); }
            catch (OperationCanceledException) { return; }
        }
    }

    private async Task RunTelemetryAsync(ClientWebSocket socket, string id, CancellationToken token, CancellationToken connection)
    {
        try
        {
            await dispatcher.RunTelemetryAsync(async (method, item) =>
            {
                token.ThrowIfCancellationRequested();
                object message = item.Error is { } error
                    ? new { type = "telemetry_update", id, method, version = item.Version, error }
                    : new { type = "telemetry_update", id, method, version = item.Version, result = item.Result };
                var payload = JsonSerializer.SerializeToUtf8Bytes(message, Json);
                if (payload.Length > 64 * 1024)
                    payload = JsonSerializer.SerializeToUtf8Bytes(new
                    {
                        type = "telemetry_update", id, method, version = item.Version,
                        error = new CapabilityError("result_too_large", "数据超出消息大小限制。")
                    }, Json);
                await SendPayloadAsync(socket, payload, connection);
            }, token);
        }
        catch (OperationCanceledException) when (token.IsCancellationRequested) { }
        catch { socket.Abort(); }
    }

    private async Task ExecuteRequestAsync(ClientWebSocket socket, JsonElement request, CancellationToken token)
    {
        try
        {
            var id = request.GetProperty("id").GetString()!;
            object response;
            try
            {
                var (method, version, parameters) = ReadRequest(request);
                var result = await dispatcher.InvokeAsync(method, version, parameters, token);
                response = new { type = "response", id, result };
            }
            catch (AgentActionException e)
            { response = new { type = "response", id, error = new { code = e.Code, message = e.Message } }; }
            catch (Exception e) when (e is not OperationCanceledException)
            { response = new { type = "response", id, error = new { code = "execution_failed", message = "设备执行失败。" } }; }
            await SendAsync(socket, response, token);
        }
        catch (OperationCanceledException) when (token.IsCancellationRequested) { }
        catch { socket.Abort(); }
    }

    private async Task OpenModuleAsync(ClientWebSocket socket, JsonElement request, AgentSettings settings, CancellationToken token)
    {
        var id = request.GetProperty("id").GetString();
        object response;
        try
        {
            if (request.EnumerateObject().Any(p => p.Name is not ("type" or "id" or "module" or "version")) ||
                !request.TryGetProperty("version", out var version) || version.ValueKind != JsonValueKind.Number || !version.TryGetInt32(out var v) || v != 1 ||
                !request.TryGetProperty("module", out var name) || name.ValueKind != JsonValueKind.String)
                throw new AgentActionException("invalid_module_request", "模块打开请求无效。");
            var module = name.GetString();
            using var deadline = CancellationTokenSource.CreateLinkedTokenSource(token);
            deadline.CancelAfter(TimeSpan.FromSeconds(8));
            if (module == "workshop" && openWorkshop is not null) await openWorkshop(deadline.Token);
            else throw new AgentActionException("unsupported_module", "设备不支持此模块或版本。");
            token.ThrowIfCancellationRequested();
            var path = "/ws/workshop/client";
            response = new { type = "module_response", id, result = new { module, version = 1, path } };
        }
        catch (AgentActionException e) { response = new { type = "module_response", id, error = new { code = e.Code, message = e.Message } }; }
        catch (OperationCanceledException) when (!token.IsCancellationRequested) { response = new { type = "module_response", id, error = new { code = "module_timeout", message = "模块连接未就绪，请稍后重试。" } }; }
        catch (Exception e) when (e is not OperationCanceledException) { response = new { type = "module_response", id, error = new { code = "module_failed", message = "模块连接失败，请检查设备状态。" } }; }
        await SendAsync(socket, response, token);
    }

    internal static (string Method, int Version, JsonElement Parameters) ReadRequest(JsonElement request)
    {
        if (!request.TryGetProperty("method", out var method) || method.ValueKind != JsonValueKind.String || string.IsNullOrEmpty(method.GetString())
            || !request.TryGetProperty("version", out var version) || version.ValueKind != JsonValueKind.Number || !version.TryGetInt32(out var number) || number < 1
            || !request.TryGetProperty("params", out var parameters) || parameters.ValueKind != JsonValueKind.Object)
            throw new AgentActionException("invalid_request", "命令需要名称、正整数版本及对象参数。");
        foreach (var field in request.EnumerateObject())
            if (field.Name is not ("type" or "id" or "method" or "version" or "params"))
                throw new AgentActionException("invalid_request", "命令包含不支持的字段。");
        return (method.GetString()!, number, parameters);
    }

    private Task SendAsync(ClientWebSocket socket, object value, CancellationToken token) =>
        SendPayloadAsync(socket, JsonSerializer.SerializeToUtf8Bytes(value, Json), token);

    private async Task SendPayloadAsync(ClientWebSocket socket, byte[] payload, CancellationToken token)
    {
        using var deadline = CancellationTokenSource.CreateLinkedTokenSource(token);
        deadline.CancelAfter(TimeSpan.FromSeconds(5));
        await writing.WaitAsync(deadline.Token);
        try { await socket.SendAsync(payload, WebSocketMessageType.Text, true, deadline.Token); }
        finally { writing.Release(); }
    }
    private static async Task<JsonDocument> ReceiveAsync(ClientWebSocket socket, CancellationToken token)
    {
        using var stream = new MemoryStream();
        var buffer = new byte[4096];
        while (true)
        {
            var read = await socket.ReceiveAsync(new ArraySegment<byte>(buffer), token);
            if (read.MessageType == WebSocketMessageType.Close)
            {
                if (read.CloseStatus == WebSocketCloseStatus.PolicyViolation) throw new AuthenticationException("服务端拒绝设备身份。");
                throw new IOException("连接已关闭。");
            }
            if (read.MessageType != WebSocketMessageType.Text || stream.Length + read.Count > 1024 * 1024) throw new IOException("消息格式或长度无效。");
            stream.Write(buffer, 0, read.Count);
            if (read.EndOfMessage) return JsonDocument.Parse(stream.ToArray());
        }
    }
}
