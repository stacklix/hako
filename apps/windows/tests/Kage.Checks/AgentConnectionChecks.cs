using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.Sockets;
using System.Net.WebSockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Channels;
using System.Threading.Tasks;
using Kage.Core;

internal static class AgentConnectionChecks
{
    private const string PrivateText = "PRIVATE-CREDENTIAL-MUST-NOT-BE-LOGGED";
    private static TaskCompletionSource Signal() => new(TaskCreationOptions.RunContinuationsAsynchronously);

    private sealed class Dispatcher : IAgentDispatcher
    {
        internal readonly TaskCompletionSource Entered = Signal(), Cancelled = Signal(), Release = Signal();
        internal int TelemetryCalls, Requests;
        internal bool FailCapabilities;
        public IReadOnlyList<AgentCapability> Capabilities
        {
            get
            {
                if (FailCapabilities)
                {
                    FailCapabilities = false;
                    throw new AggregateException(new ArgumentException(PrivateText));
                }
                return [new("query.fixture", 1)];
            }
        }
        public Task<object?> InvokeAsync(string method, int version, JsonElement parameters, CancellationToken token)
        { Interlocked.Increment(ref Requests); return Task.FromResult<object?>(new { value = 42 }); }
        public async Task RunTelemetryAsync(Func<string, CapabilityData, Task> publish, CancellationToken token)
        {
            var call = Interlocked.Increment(ref TelemetryCalls);
            using var registration = token.Register(() => {
                Cancelled.TrySetResult();
                if (call == 1) Release.Task.GetAwaiter().GetResult();
                throw new InvalidOperationException(PrivateText);
            });
            Entered.TrySetResult();
            await Task.Delay(Timeout.Infinite, token);
        }
        public ValueTask DisposeAsync() { Release.TrySetResult(); return ValueTask.CompletedTask; }
    }

    private sealed class Server : IAsyncDisposable
    {
        private readonly HttpListener listener = new();
        private readonly CancellationTokenSource stopping = new(TimeSpan.FromSeconds(60));
        private readonly RSA key = RSA.Create(2048);
        private readonly Channel<WebSocket> authenticated = Channel.CreateUnbounded<WebSocket>();
        private readonly List<WebSocket> sockets = new();
        private readonly Task accepting;
        internal AgentSettings Settings { get; }
        internal bool RejectAuthentication;
        internal int Accepted, Rejected;

        internal Server()
        {
            // Reserve/bind under the same registry lock as other local services.
            var registry = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".codex", "server.json");
            Directory.CreateDirectory(Path.GetDirectoryName(registry)!);
            using var registryLock = new FileStream(registry + ".lock", FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None);
            var reserved = File.Exists(registry) ? JsonDocument.Parse(File.ReadAllText(registry)) : null;
            using (reserved)
            {
                var ports = reserved?.RootElement.GetProperty("services").EnumerateArray()
                    .Select(service => service.GetProperty("port").GetInt32()).ToHashSet() ?? [];
                for (var attempt = 0; ; attempt++)
                {
                    if (attempt == 32) throw new IOException("Cannot bind a temporary connection fixture port");
                    var probe = new TcpListener(IPAddress.IPv6Any, 0);
                    probe.Server.DualMode = true;
                    probe.Start();
                    var port = ((IPEndPoint)probe.LocalEndpoint).Port;
                    probe.Stop();
                    if (ports.Contains(port)) continue;
                    var origin = $"http://127.0.0.1:{port}";
                    listener.Prefixes.Clear(); listener.Prefixes.Add(origin + "/");
                    try { listener.Start(); }
                    catch (HttpListenerException) { continue; }
                    Settings = new AgentSettings(origin, "fixture", key.ExportPkcs8PrivateKeyPem());
                    break;
                }
            }
            accepting = AcceptAsync();
        }

        private async Task AcceptAsync()
        {
            try
            {
                while (!stopping.IsCancellationRequested)
                {
                    var request = await listener.GetContextAsync().WaitAsync(stopping.Token);
                    if (request.Request.Url?.AbsolutePath == "/api/v1/version")
                    {
                        var body = JsonSerializer.SerializeToUtf8Bytes(new { serverVersion = "0.12.0", minimumAgentVersion = "1.7.0" });
                        request.Response.ContentType = "application/json";
                        await request.Response.OutputStream.WriteAsync(body, stopping.Token);
                        request.Response.Close();
                        continue;
                    }
                    var socket = (await request.AcceptWebSocketAsync(null)).WebSocket;
                    sockets.Add(socket);
                    try
                    {
                        var hello = await ReadAsync(socket, stopping.Token);
                        var payload = Encoding.UTF8.GetBytes("hako-agent-auth/v4\n" + Settings.Url + "\nfixture\n" + hello.GetProperty("keyId").GetString() + "\nnonce");
                        await SendAsync(socket, new { type = "challenge", payload = Convert.ToBase64String(payload) });
                        var proof = await ReadAsync(socket, stopping.Token);
                        if (!key.VerifyData(payload, Convert.FromBase64String(proof.GetProperty("signature").GetString()!), HashAlgorithmName.SHA256, RSASignaturePadding.Pss))
                            throw new Exception("Device proof invalid");
                        if (RejectAuthentication)
                        {
                            Interlocked.Increment(ref Rejected);
                            await SendAsync(socket, new { type = "rejected" });
                            continue;
                        }
                        await SendAsync(socket, new { type = "authenticated", agentId = "fixture" });
                        Interlocked.Increment(ref Accepted);
                        await authenticated.Writer.WriteAsync(socket, stopping.Token);
                    }
                    catch (Exception error) when (error is WebSocketException or IOException) { socket.Abort(); }
                }
            }
            catch (OperationCanceledException) when (stopping.IsCancellationRequested) { }
            catch (HttpListenerException) when (stopping.IsCancellationRequested) { }
        }

        internal async Task<WebSocket> NextAsync() => await authenticated.Reader.ReadAsync(stopping.Token).AsTask().WaitAsync(TimeSpan.FromSeconds(20));
        public async ValueTask DisposeAsync()
        {
            await stopping.CancelAsync(); listener.Close();
            await accepting;
            foreach (var socket in sockets) socket.Dispose();
            stopping.Dispose(); key.Dispose();
        }
    }

    private static Task SendAsync(WebSocket socket, object message) => socket.SendAsync(
        new ArraySegment<byte>(JsonSerializer.SerializeToUtf8Bytes(message)), WebSocketMessageType.Text, true, CancellationToken.None);
    private static async Task<JsonElement> ReadAsync(WebSocket socket, CancellationToken token = default)
    {
        using var deadline = CancellationTokenSource.CreateLinkedTokenSource(token);
        deadline.CancelAfter(TimeSpan.FromSeconds(10));
        using var bytes = new MemoryStream();
        var buffer = new byte[4096];
        WebSocketReceiveResult frame;
        do
        {
            frame = await socket.ReceiveAsync(buffer, deadline.Token);
            if (frame.MessageType == WebSocketMessageType.Close) throw new IOException("Device closed socket");
            bytes.Write(buffer, 0, frame.Count);
        } while (!frame.EndOfMessage);
        using var document = JsonDocument.Parse(bytes.ToArray());
        return document.RootElement.Clone();
    }
    private static async Task UntilAsync(Func<bool> condition)
    {
        using var deadline = new CancellationTokenSource(TimeSpan.FromSeconds(3));
        while (!condition()) await Task.Delay(10, deadline.Token);
    }

    internal static async Task RunAsync()
    {
        var profile = Path.Combine(Path.GetTempPath(), "hako-connection-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(profile);
        var dispatcher = new Dispatcher { FailCapabilities = true };
        await using var server = new Server();
        await using var connection = new AgentConnection(dispatcher, dataDirectory: profile);
        try
        {
            await connection.StartAsync(server.Settings);
            var first = await server.NextAsync();
            await UntilAsync(() => connection.Status.State == "connected");
            await SendAsync(first, new { type = "telemetry_start", id = "one" });
            await dispatcher.Entered.Task.WaitAsync(TimeSpan.FromSeconds(3));
            first.Abort();
            await dispatcher.Cancelled.Task.WaitAsync(TimeSpan.FromSeconds(3));
            if (connection.Status.State == "connected" || connection.Status.AgentId is not null)
                throw new Exception("Disconnected socket stayed online during blocked cancellation");
            // A failed/blocked callback must not prevent a fresh authenticated session.
            var second = await server.NextAsync();
            await UntilAsync(() => connection.Status.State == "connected");
            dispatcher.Release.TrySetResult();
            await SendAsync(second, new { type = "ping" });
            if ((await ReadAsync(second)).GetProperty("type").GetString() != "pong") throw new Exception("Recovered connection cannot answer heartbeat");
            await SendAsync(second, new { type = "request", id = "read", method = "query.fixture", version = 1, @params = new { } });
            if ((await ReadAsync(second)).GetProperty("result").GetProperty("value").GetInt32() != 42)
                throw new Exception("Recovered connection cannot forward commands");
            await SendAsync(second, new { type = "telemetry_start", id = "two" });
            await UntilAsync(() => dispatcher.TelemetryCalls == 2);
            await connection.StopAsync().WaitAsync(TimeSpan.FromSeconds(8));
            if (connection.Status.State != "disconnected" || connection.Status.AgentId is not null)
                throw new Exception("Stop failed to clear authenticated state after callback exception");
            await connection.StartAsync(server.Settings);
            var third = await server.NextAsync();
            await UntilAsync(() => connection.Status.State == "connected");
            await SendAsync(third, new { type = "ping" });
            if ((await ReadAsync(third)).GetProperty("type").GetString() != "pong" || dispatcher.Requests != 1)
                throw new Exception("Explicit reconnect failed or replayed a command");
            await connection.StopAsync();
            server.RejectAuthentication = true;
            await connection.StartAsync(server.Settings);
            await UntilAsync(() => connection.Status.State == "authentication_failed");
            await Task.Delay(TimeSpan.FromSeconds(3));
            if (server.Accepted != 3 || server.Rejected != 1 || connection.Status.AgentId is not null)
                throw new Exception("Authentication refusal was retried or kept the previous identity");
            var logPath = Path.Combine(profile, "logs", "local-rpc-connection.jsonl");
            await UntilAsync(() => File.ReadAllText(logPath).Contains("session_cancel_failed", StringComparison.Ordinal));
            var log = File.ReadAllText(logPath);
            if (!log.Contains("AggregateException", StringComparison.Ordinal) || !log.Contains("InvalidOperationException", StringComparison.Ordinal) ||
                !log.Contains("cleanup_timeout", StringComparison.Ordinal) || log.Contains(PrivateText, StringComparison.Ordinal) ||
                log.Contains("PRIVATE KEY", StringComparison.Ordinal)) throw new Exception("Connection diagnostics missing or leaked private data");
        }
        finally
        {
            dispatcher.Release.TrySetResult();
            await connection.StopAsync();
            Directory.Delete(profile, true);
        }
        Console.WriteLine("PASS: aggregate recovery, immediate offline state during blocked cleanup, fresh authentication, heartbeat/command forwarding, explicit stop/reconnect and private diagnostics.");
    }
}
